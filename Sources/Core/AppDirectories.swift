import Foundation

/// Where the app keeps its files, and the one place that knows the folder used to be
/// called something else.
///
/// The app was renamed from Kitchen Status Board to DayBoard. The bundle identifier did
/// *not* change (see `project.yml`), so the sandbox container is the same and the old
/// folder is still sitting inside it — but a fresh install would look under the new name
/// and find nothing. Rather than leave a user's layout and photos stranded, the first
/// access moves the old folder into place.
///
/// Done in code rather than by hand so it works on every machine the board is installed
/// on, not just the one it was renamed on.
public enum AppDirectories {
    public static let folderName = "DayBoard"
    private static let legacyFolderName = "KitchenStatusBoard"

    /// The app's Application Support folder, migrated and created as needed.
    public static let support: URL = {
        let root = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let current = root.appendingPathComponent(folderName, isDirectory: true)
        let legacy = root.appendingPathComponent(legacyFolderName, isDirectory: true)

        let manager = FileManager.default
        // Only when the new one is genuinely absent: if both exist, the new one is
        // authoritative and the old is a leftover. Never overwrite live data.
        if !manager.fileExists(atPath: current.path),
           manager.fileExists(atPath: legacy.path) {
            try? manager.moveItem(at: legacy, to: current)
        }

        try? manager.createDirectory(at: current, withIntermediateDirectories: true)
        return current
    }()
}
