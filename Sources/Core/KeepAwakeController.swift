import Foundation

/// Owns the `ProcessInfo` activity assertion that stops this Mac idling while the board is up.
///
/// The assertion used to be taken unconditionally in `application(_:didFinishLaunchingWithOptions:)`
/// and never released. That is exactly right for a panel bolted to a kitchen wall and wrong
/// for every other Mac: an app that silently prevents sleep for as long as it is open, with
/// no setting and no indication it is doing so, is not something to put in front of App
/// Review — or in front of someone who opened it on a laptop to try it out.
///
/// So it is still on by default, and now it can be turned off.
@MainActor
public final class KeepAwakeController {
    /// Namespace used in `SettingsStore.integrationPrefs`. Reusing the existing per-integration
    /// bag rather than adding a field to `Persisted` keeps `settings.json` readable by older
    /// builds, which matters because that file gets copied between the dev Mac and the panel.
    public static let preferenceNamespace = "board"
    public static let preferenceKey = "keep_awake"

    private let begin: (String) -> NSObjectProtocol
    private let end: (NSObjectProtocol) -> Void
    private var token: NSObjectProtocol?

    /// Whether the assertion is held right now.
    public var isHoldingAssertion: Bool { token != nil }

    public init(
        begin: @escaping (String) -> NSObjectProtocol = { reason in
            // Unchanged from what the app has always asserted, so enabling this setting
            // reproduces the old behaviour exactly. `.userInitiated` already implies
            // `.idleSystemSleepDisabled`; it is spelled out because the intent is to keep the
            // whole machine up, not merely the panel, and that should not rest on a reader
            // knowing what `.userInitiated` expands to.
            ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled, .userInitiated],
                reason: reason
            )
        },
        end: @escaping (NSObjectProtocol) -> Void = { ProcessInfo.processInfo.endActivity($0) }
    ) {
        self.begin = begin
        self.end = end
    }

    /// Absent means on. An existing install must not quietly start letting the wall panel
    /// blank just because it was upgraded to a build that knows about this setting.
    public static func isEnabled(storedValue: String?) -> Bool {
        guard let storedValue else { return true }
        return storedValue != "false"
    }

    public static func isEnabled(in settings: SettingsStore) -> Bool {
        isEnabled(storedValue: settings.pref(preferenceNamespace, preferenceKey))
    }

    /// Shown against the process in `pmset -g assertions` while the board holds the display
    /// awake, so it names the app as the user knows it. Named here rather than inlined so a
    /// rename has one place to change and a test can assert it.
    nonisolated public static let assertionReason = "Dayview Cam is showing the board"

    /// Takes or releases the assertion. Idempotent: calling it repeatedly with the same value
    /// does not stack assertions, which would leak one per call and never be balanced.
    public func apply(enabled: Bool) {
        switch (enabled, token) {
        case (true, nil):
            token = begin(Self.assertionReason)
        case (false, let current?):
            end(current)
            token = nil
        default:
            break
        }
    }

    /// Persists the choice and makes it take effect immediately.
    public func setEnabled(_ enabled: Bool, in settings: SettingsStore) {
        settings.setPref(Self.preferenceNamespace, Self.preferenceKey, enabled ? "true" : "false")
        apply(enabled: enabled)
    }
}
