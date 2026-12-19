import XCTest

/// The first sign-in, against a pretend GitHub: `github-stub.py <folder> <port>`, with its address in TEST_RUNNER_GITHUB.
/// The folder holds fixtures/rust-key.json as sync-key.json, so it's encrypted with the passphrase below.
@MainActor final class FirstRunTests: Walk {
    /// In the shape of GitHub's own tokens, because Valerie sends nothing else there.
    private func token(_ name: String) -> String { "github_pat_" + name + String(repeating: "_", count: 40) }

    private func paste(_ text: String) {
        UIPasteboard.general.string = text
        let button = app.buttons["Paste"]
        wait(button)
        until("Paste never turned on") { button.isEnabled }
        button.tap()
    }

    private func begin(_ profile: String) throws {
        guard let address = env["GITHUB"] else { throw XCTSkip("no pretend GitHub") }
        app = XCUIApplication()
        app.launchEnvironment = ["VALERIE_PROFILE": profile, "VALERIE_FRESH": "1", "VALERIE_GITHUB_API": address]
        app.launch()
        wait(app.buttons["Sync With My Computer"], 40)
        app.buttons["Sync With My Computer"].tap()
        wait(app.buttons["Make a Token on GitHub"])
    }

    private func says(_ words: String) { wait(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch) }

    func testSignInWithAToken() throws {
        try begin("first")
        settle()
        shot("first-token")
        paste("my bank password")
        says("isn’t a GitHub token")
        shot("first-not-a-token")
        check(UIPasteboard.general.hasStrings, "it cleared a clipboard that wasn’t its own")
        paste(token("nonsense"))
        says("GitHub didn't accept")
        paste(token("norepos"))
        says("can’t open any private repo")
        shot("first-no-repos")
        paste(" " + token("good") + "\n")
        // One tap later: no list to choose from, and the passphrase field is right there.
        let field = app.secureTextFields["Passphrase"]
        wait(field)
        settle()
        check(!UIPasteboard.general.hasStrings, "the token is still on the clipboard")
        shot("first-passphrase")
        field.tap()
        field.typeText("not the passphrase\n")
        says("not the passphrase")
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20) + "correct horse battery staple\n")
        wait(app.buttons["Start Browsing"], 40)
        settle()
        shot("first-ready")
        app.buttons["Start Browsing"].tap()
        openTabs()
        settle()
        shot("first-tabs")
    }

    func testTokenThatCannotSave() throws {
        try begin("readonly")
        paste(token("readonly"))
        let field = app.secureTextFields["Passphrase"]
        if field.waitForExistence(timeout: 10) {
            field.tap()
            field.typeText("correct horse battery staple\n")
        }
        says("not save to it")
        shot("first-read-only")
        app.buttons["Use Another Token"].tap()
        paste(token("two"))
        wait(app.buttons["someone/settings"])
        shot("first-two-repos")
    }

    /// A save that fails is tried again by itself, as the message says.
    func testTriesAgainByItself() throws {
        try begin("flaky")
        paste(token("flaky"))
        let field = app.secureTextFields["Passphrase"]
        if field.waitForExistence(timeout: 10) {
            field.tap()
            field.typeText("correct horse battery staple\n")
        }
        says("Valerie tries again later")
        shot("first-failed")
        until("it never tried again", 40) { !self.app.buttons["Use Another Token"].exists && (self.app.buttons["Start Browsing"].exists || self.app.buttons["Done"].exists) }
        shot("first-tried-again")
    }

    func testTheTokenPageOpens() throws {
        try begin("page")
        app.buttons["Make a Token on GitHub"].tap()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 20))
        settle(6)
        shot("first-github")
    }
}
