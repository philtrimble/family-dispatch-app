import Foundation

/// Calls into the loaded AppKit bundle.
///
/// Dispatch is by selector rather than by casting to `KioskGlue`. The protocol is compiled
/// into both the app and the bundle, which makes two distinct Swift types with the same name,
/// and `as? KioskGlue` across that boundary always fails — quietly, leaving the board in
/// native full-screen with no sign of why. `responds(to:)` checks the same thing honestly:
/// that the object can actually do what is about to be asked of it.
@MainActor
public struct KioskGlueProxy {
    private static let enterSelector = Selector(("enterKioskFullScreen"))
    private static let exitSelector = Selector(("exitKioskFullScreen"))
    /// Not required by `init?`: a bundle built before this existed must still load and give
    /// a working board, so this one is checked at the call site instead.
    private static let hideButtonsSelector = Selector(("hideWindowButtons"))

    private let object: NSObject

    init?(_ object: NSObject) {
        guard object.responds(to: Self.enterSelector),
              object.responds(to: Self.exitSelector) else { return nil }
        self.object = object
    }

    public func enterKioskFullScreen() { _ = object.perform(Self.enterSelector) }
    public func exitKioskFullScreen() { _ = object.perform(Self.exitSelector) }

    /// No-op if the loaded bundle predates this method.
    public func hideWindowButtons() {
        guard object.responds(to: Self.hideButtonsSelector) else { return }
        _ = object.perform(Self.hideButtonsSelector)
    }
}

/// Loads the AppKit bundle from `Contents/PlugIns` and hands back a proxy to its principal
/// object.
///
/// Every failure here is survivable: without the glue the board falls back to native
/// full-screen in a Space of its own, which is how it has always behaved. That is why nothing
/// in here throws or traps — but it does log, because a silent fallback is exactly what made
/// the protocol-cast bug hard to see.
@MainActor
public enum KioskGlueLoader {
    public static let bundleName = "MacKioskGlue.bundle"

    private static var cached: KioskGlueProxy??

    public static func load() -> KioskGlueProxy? {
        if let cached { return cached }
        let resolved = resolve()
        cached = resolved
        return resolved
    }

    private static func resolve() -> KioskGlueProxy? {
        #if targetEnvironment(macCatalyst)
        guard let pluginsURL = Bundle.main.builtInPlugInsURL else {
            NSLog("[KioskGlue] no builtInPlugInsURL"); return nil
        }
        let url = pluginsURL.appendingPathComponent(bundleName)
        guard let bundle = Bundle(url: url) else {
            NSLog("[KioskGlue] no bundle at %@", url.path); return nil
        }
        guard bundle.load() else {
            NSLog("[KioskGlue] bundle.load() failed at %@", url.path); return nil
        }
        guard let principal = bundle.principalClass as? NSObject.Type else {
            NSLog("[KioskGlue] principalClass missing or not NSObject"); return nil
        }
        guard let proxy = KioskGlueProxy(principal.init()) else {
            NSLog("[KioskGlue] principal class does not respond to the kiosk selectors")
            return nil
        }
        return proxy
        #else
        return nil
        #endif
    }
}
