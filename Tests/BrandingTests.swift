import XCTest
@testable import DayBoard

/// Guards the strings a user actually reads against the rename.
///
/// The app is called Dayview Cam. The Xcode target, the product name, the bundle
/// identifier and the on-disk app are all still DayBoard, each for a concrete reason listed
/// in project.yml -- so a blanket find-and-replace is wrong, and "does this file mention
/// DayBoard?" is not the question. The question is narrower: does any string macOS shows
/// to a person still say it?
///
/// This has been missed twice. The NS*UsageDescription strings went into the first App
/// Store submission archive reading "DayBoard shows your HomeKit cameras...", which macOS
/// displays verbatim in the permission prompt, so the old name would have gone in front of
/// App Review and every user who ever granted a permission.
///
/// Asserted against project.yml rather than the bundle because project.yml is the source of
/// truth -- Info.plist is generated from it and gitignored -- and because Bundle.main in a
/// unit test is the test target, not the app.
final class BrandingTests: XCTestCase {

    private static let appStoreName = "Dayview Cam"

    private func projectYAML() throws -> String {
        let root = URL(fileURLWithPath: #filePath)        // Tests/BrandingTests.swift
            .deletingLastPathComponent()                   // Tests/
            .deletingLastPathComponent()                   // repository root
        let url = root.appendingPathComponent("project.yml")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Every permission prompt names the app. macOS renders these verbatim.
    func testPermissionPromptsUseTheAppStoreName() throws {
        let yaml = try projectYAML()
        var checked = 0
        for line in yaml.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard !text.hasPrefix("#"),
                  text.contains("UsageDescription"),
                  let colon = text.firstIndex(of: ":") else { continue }
            let key = String(text[text.startIndex..<colon])
            let value = String(text[text.index(after: colon)...])
                .trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            guard !value.isEmpty else { continue }
            checked += 1
            XCTAssertFalse(value.contains("DayBoard"),
                           "\(key) still says DayBoard; macOS shows this verbatim in the prompt")
            XCTAssertTrue(value.contains(Self.appStoreName),
                          "\(key) should name the app as \(Self.appStoreName): \(value)")
        }
        XCTAssertGreaterThanOrEqual(checked, 5,
                                    "expected to find the usage descriptions; if the file moved, "
                                    + "this test is silently checking nothing")
    }

    /// The display name is what the menu bar, the Finder and App Review all show.
    func testBundleDisplayNameIsTheAppStoreName() throws {
        let yaml = try projectYAML()
        XCTAssertTrue(yaml.contains("CFBundleDisplayName: \(Self.appStoreName)")
                      || yaml.contains("CFBundleDisplayName: \"\(Self.appStoreName)\""),
                      "CFBundleDisplayName must be \(Self.appStoreName)")
    }

    /// The identifiers that must NOT follow the rename. Changing any of these orphans
    /// something live: the Keychain scope and sandbox container, the kitchen deploy
    /// scripts, or the settings file on every installed board.
    func testIdentifiersDeliberatelyKeepTheOldName() throws {
        let yaml = try projectYAML()
        XCTAssertTrue(yaml.contains("PRODUCT_BUNDLE_IDENTIFIER: com.trimble.kitchenboard")
                      || yaml.contains("com.trimble.kitchenboard"),
                      "the bundle identifier must stay com.trimble.kitchenboard")
        XCTAssertTrue(yaml.contains("name: DayBoard"),
                      "the Xcode project name must stay DayBoard; Tools/*.sh and CI depend on it")
    }

    /// The power assertion reason is visible in `pmset -g assertions` while the board runs.
    func testKeepAwakeReasonUsesTheAppStoreName() {
        XCTAssertFalse(KeepAwakeController.assertionReason.contains("DayBoard"))
        XCTAssertTrue(KeepAwakeController.assertionReason.contains(Self.appStoreName))
    }
}
