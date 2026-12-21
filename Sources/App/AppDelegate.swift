import UIKit

/// Sets up the 24×7 kiosk behavior at launch:
///  - the keep-awake assertion, if the user has not turned it off (see `KeepAwakeController`),
///  - hidden idle timer,
///  - Catalyst window chrome + kiosk full-screen (see `KioskWindow`).
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // On by default, so a panel already on a wall keeps behaving the way it always has.
        let composition = AppComposition.shared
        composition.keepAwake.apply(enabled: KeepAwakeController.isEnabled(in: composition.settings))
        application.isIdleTimerDisabled = true
        observeSceneActivation()
        return true
    }

    /// `configurationForConnecting` is not called under the SwiftUI `App` lifecycle, so the
    /// scene is caught here instead — this notification fires for the scene SwiftUI builds.
    private func observeSceneActivation() {
        NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification, object: nil, queue: .main
        ) { note in
            guard let windowScene = note.object as? UIWindowScene else { return }
            MainActor.assumeIsolated {
                let settings = AppComposition.shared.settings
                KioskWindow.apply(to: windowScene,
                                  fillScreen: KioskDisplayPreference.isEnabled(in: settings))
            }
        }
    }
}
