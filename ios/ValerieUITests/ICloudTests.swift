import XCTest

/// Syncing through iCloud, with a folder in its place: a simulator isn't signed in to iCloud.
@MainActor final class ICloudTests: Walk {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "icloud-" + UUID().uuidString)

    private func begin(_ profile: String) throws {
        try? FileManager.default.createDirectory(at: folder.appending(path: "devices"), withIntermediateDirectories: true)
        app = XCUIApplication()
        app.launchEnvironment = ["VALERIE_PROFILE": profile, "VALERIE_FRESH": "1", "VALERIE_ICLOUD_FOLDER": folder.path]
        app.launch()
        setUp(until: app.buttons["Sync Through iCloud"])
        shot("icloud-ways")
        app.buttons["Sync Through iCloud"].tap()
        wait(app.buttons["Use iCloud"])
        shot("icloud-start")
        app.buttons["Use iCloud"].tap()
    }

    private func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: name).path) }

    /// The first phone chooses the passphrase, and the next one is asked for it.
    func testPhoneStartsAndAnotherJoins() throws {
        try begin("icloud-first")
        let new = app.textFields["new-passphrase"]
        wait(new)
        new.tap()
        new.typeText("too short")
        check(!app.buttons["Use This Passphrase"].isEnabled, "a short passphrase will do")
        shot("icloud-choose")
        new.typeText(" but not any more\n")
        until("sync never went on", 40) { self.app.buttons["setup-next"].exists || self.app.buttons["Done"].exists }
        check(has("sync-key.json"), "the passphrase's file never went up")
        until("this phone's tabs never went up", 20) { (try? FileManager.default.contentsOfDirectory(atPath: self.folder.appending(path: "devices").path))?.contains { $0.hasSuffix(".json.enc") } == true }

        app.terminate()
        try begin("icloud-second")
        let old = app.secureTextFields["Passphrase"]
        // The simulator's keychain may have the key from the first one already, as iCloud Keychain would.
        if old.waitForExistence(timeout: 8) {
            shot("icloud-enter")
            old.tap()
            old.typeText("too short but not any more\n")
        }
        until("the second one never joined", 40) { self.app.buttons["setup-next"].exists || self.app.buttons["Done"].exists }
    }
}
