import UIKit

/// Window setup for the wall board: no title bar, a sane minimum size, and a window that
/// fills the display without taking a Space of its own.
///
/// **This used to live in a `UIWindowSceneDelegate` and never ran.** The delegate was
/// installed from `application(_:configurationForConnecting:options:)`, but under the SwiftUI
/// `App` lifecycle `WindowGroup` creates its own scene configuration and that method is never
/// called — so neither was the delegate. The title bar was never hidden and the size
/// restriction was never applied, silently, for as long as the app has existed. Driving this
/// from `UIScene.didActivateNotification` instead means it runs under the lifecycle the app
/// actually uses.
@MainActor
enum KioskWindow {
    /// Smallest window the board may be resized to.
    ///
    /// Has to stay below the *narrow* edge of any display the board runs on, which for a wall
    /// panel is its width in portrait: the kitchen panel is 1080 x 1920, so the previous
    /// 1280 x 800 floor was wider than the whole screen and could never have been satisfied.
    static let minimumWindowSize = CGSize(width: 480, height: 480)

    private static var configuredScenes = Set<ObjectIdentifier>()

    /// Applies the kiosk treatment to a scene, once.
    static func apply(to windowScene: UIWindowScene, fillScreen: Bool) {
        guard configuredScenes.insert(ObjectIdentifier(windowScene)).inserted else { return }

        #if targetEnvironment(macCatalyst)
        if let titlebar = windowScene.titlebar {
            titlebar.titleVisibility = .hidden
            titlebar.toolbar = nil
            titlebar.separatorStyle = .none
        }
        windowScene.sizeRestrictions?.minimumSize = minimumWindowSize

        guard fillScreen else { return }
        // Deferred a turn: the AppKit window behind the scene is not necessarily in place at
        // the moment the scene activates, and there is nothing for the glue to resize until
        // it is.
        DispatchQueue.main.async {
            KioskGlueLoader.load()?.enterKioskFullScreen()
        }
        #endif
    }
}
