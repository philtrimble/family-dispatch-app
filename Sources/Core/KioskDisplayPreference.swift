import Foundation

/// Whether the board fills the screen on the Space that is already showing.
///
/// Its own preference rather than a reuse of the keep-awake one: staying awake and taking
/// over the display are different decisions, and someone running DayBoard on a Mac they also
/// work on may well want one without the other.
public enum KioskDisplayPreference {
    /// Spelled out rather than taken from `KeepAwakeController`, whose statics are
    /// main-actor isolated and so cannot initialise a nonisolated one. A test asserts the two
    /// stay equal so the duplication cannot drift.
    public static let preferenceNamespace = "board"
    public static let preferenceKey = "fill_screen"

    /// Absent means on. This is a wall-board app, and the panel it was written for should not
    /// change behaviour just because the setting gained a name.
    public static func isEnabled(storedValue: String?) -> Bool {
        guard let storedValue else { return true }
        return storedValue != "false"
    }

    @MainActor
    public static func isEnabled(in settings: SettingsStore) -> Bool {
        isEnabled(storedValue: settings.pref(preferenceNamespace, preferenceKey))
    }

    /// Persisted for the next launch. Deliberately not applied live: leaving kiosk mode means
    /// restoring a window frame and style the user has never seen, and doing that underneath
    /// them mid-session is worse than waiting for a relaunch they control.
    @MainActor
    public static func setEnabled(_ enabled: Bool, in settings: SettingsStore) {
        settings.setPref(preferenceNamespace, preferenceKey, enabled ? "true" : "false")
    }
}
