import XCTest

/// The first run: signing in to a pretend GitHub, `github-stub.py <folder> <port>`, with its address in TEST_RUNNER_GITHUB,
/// and starting without sync. Then the tour, in whatever shape the device has.
/// The folder holds fixtures/rust-key.json as sync-key.json, so it's encrypted with the passphrase below.
@MainActor final class FirstRunTests: Walk {
    /// In the shape of GitHub's own tokens, because Valerie sends nothing else there.
    private func token(_ name: String) -> String { "github_pat_" + name + String(repeating: "_", count: 40) }

    /// The buttons on the screen: the system's menus have a Settings and a Paste of their own, which are nowhere on it.
    private func seen(_ label: String) -> [XCUIElement] {
        let screen = app.windows.firstMatch.frame
        return app.buttons.matching(identifier: label).allElementsBoundByIndex.filter { $0.frame.width > 1 && screen.contains($0.frame) }
    }

    /// Their order doesn't say which one is in front, so there may only be one.
    private func paste(_ text: String) {
        UIPasteboard.general.string = text
        wait(app.buttons["Paste"].firstMatch)
        until("Paste never turned on") { self.seen("Paste").first?.isEnabled == true }
        check(seen("Paste").count == 1, "a Paste button behind this one can be reached too")
        seen("Paste")[0].tap()
    }

    /// The form behind GitHub's page has a Paste button too: this one is in the row of Next step.
    private func pasteInGuide() {
        let row = app.buttons["Next step"].frame.midY
        until("no Paste button beside the steps") { self.seen("Paste").contains { abs($0.frame.midY - row) < 12 } }
        seen("Paste").first { abs($0.frame.midY - row) < 12 }?.tap()
    }

    private func begin(_ profile: String, byToken: Bool = true) throws {
        guard let address = env["GITHUB"] else { throw XCTSkip("no pretend GitHub") }
        app = XCUIApplication()
        app.launchEnvironment = ["VALERIE_PROFILE": profile, "VALERIE_FRESH": "1", "VALERIE_GITHUB_API": address, "VALERIE_GITHUB_SITE": address]
        app.launch()
        setUp(until: app.buttons["Sync Through GitHub"])
        app.buttons["Sync Through GitHub"].tap()
        wait(app.buttons["Sign In With GitHub"])
        if byToken {
            app.buttons["Use a Token Instead"].tap()
            wait(app.buttons["Open GitHub"])
        }
        check(!app.buttons["tabs"].exists && !toggle.exists, "the app behind the first run can be reached")
    }

    private func says(_ words: String) { wait(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch) }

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
        // Valerie syncs by itself about ten seconds after the token, while you're still typing.
        field.tap()
        field.typeText("not the ")
        settle(14)
        shot("first-passphrase-after-sync")
        app.typeText("passphrase\n")
        says("not the passphrase")
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 20) + "correct horse battery staple\n")
        wait(app.buttons["setup-next"], 40)
        settle()
        shot("first-ready")
        app.buttons["setup-next"].tap()
        allowNotifications()
        wait(tourNext)
        app.buttons["Skip"].tap()
        openTabs()
        settle()
        shot("first-tabs")
    }

    /// A code to type on GitHub's page, which goes away by itself once the code has worked.
    func testSignInWithGitHub() throws {
        try begin("oauth", byToken: false)
        settle()
        shot("first-sign-in")
        app.buttons["Sign In With GitHub"].tap()
        wait(app.staticTexts["C0DE-1234"])
        app.buttons["Cancel"].tap()
        wait(app.buttons["Use a Token Instead"])
        app.buttons["Sign In With GitHub"].tap()
        wait(app.buttons["Copy Code and Open GitHub"])
        settle()
        shot("first-code")
        app.buttons["Copy Code and Open GitHub"].tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if springboard.alerts.buttons["Continue"].waitForExistence(timeout: 10) { springboard.alerts.buttons["Continue"].tap() }
        let allow = app.webViews.buttons["Authorize Valerie"].firstMatch
        wait(allow, 40)
        settle()
        shot("first-code-page")
        allow.tap()
        // The phone remembers the passphrase's key if another test unlocked this repo before.
        until("the sign-in never arrived", 30) { self.app.secureTextFields["Passphrase"].exists || self.app.buttons["setup-next"].exists }
        until("GitHub's page stayed open") { !self.app.webViews.firstMatch.exists }
        settle()
        shot("first-signed-in")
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
        app.buttons["someone/notes"].tap()
        says("isn’t a repo that Valerie syncs with")
        check(app.buttons["someone/settings"].exists, "there’s nothing left to pick")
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
        until("it never tried again", 40) { !self.app.buttons["Use Another Token"].exists && (self.app.buttons["setup-next"].exists || self.app.buttons["Done"].exists) }
        shot("first-tried-again")
    }

    /// Each of these says what to do about it, and the next token can be pasted right away.
    func testWrongRepos() throws {
        try begin("wrong")
        paste(token("wrong"))
        says("someone/notes isn’t a repo that Valerie syncs with")
        shot("first-wrong-repo")
        paste(token("closed"))
        says("set “Contents” to “Read and write”")
        shot("first-no-permission")
        paste(token("empty"))
        says("is still empty")
        shot("first-empty-repo")
        check(app.buttons["Continue"].exists, "no way on once the computer has synced")
    }

    /// GitHub's page with the steps under it, from signing in to the pasted token.
    func testGuideOnGitHub() throws {
        try begin("guide")
        app.buttons["Open GitHub"].tap()
        let step = app.descendants(matching: .any)["github-step"].firstMatch, web = app.webViews.firstMatch
        func shows(_ words: String) { until("the step isn’t “\(words)”", 20) { step.exists && step.label.contains(words) } }
        wait(web.buttons["Sign in"], 40)
        shows("Sign in with the GitHub account")
        settle()
        shot("guide-1-sign-in")
        web.textFields.firstMatch.tap()
        web.textFields.firstMatch.typeText("someone")
        web.secureTextFields.firstMatch.tap()
        web.secureTextFields.firstMatch.typeText("pass\n")
        wait(web.buttons["Generate token"])
        shows("Only select repositories")
        settle()
        shot("guide-2-repo")
        app.buttons["Next step"].tap()
        shows("Generate token")
        shot("guide-3-generate")
        web.swipeUp()
        web.buttons["Generate token"].tap()
        wait(web.buttons["Copy token"])
        shows("Copy the new token")
        UIPasteboard.general.string = "something else"
        pasteInGuide()
        shows("isn’t a GitHub token")
        web.buttons["Copy token"].tap()
        wait(web.buttons["Copied!"])
        shot("guide-4-copy")
        pasteInGuide()
        // The phone remembers the passphrase's key if another test unlocked this repo before.
        until("the token didn’t sign in", 20) { self.app.secureTextFields["Passphrase"].exists || self.app.buttons["setup-next"].exists }
        check(!UIPasteboard.general.hasStrings, "the token is still on the clipboard")
    }

    /// Closing GitHub halfway leaves the steps and the way without sync.
    func testChangingYourMind() throws {
        try begin("mind")
        app.buttons["Open GitHub"].tap()
        wait(app.webViews.firstMatch)
        app.buttons["Close"].tap()
        wait(app.buttons["Open GitHub"])
        app.buttons["Back"].tap()
        wait(app.buttons["Sync Through GitHub"])
        startWithoutSync()
        wait(tourNext)
    }

    // MARK: without sync, and the tour

    private var tourNext: XCUIElement { app.buttons["tour-next"] }

    private func openSettings() {
        openTabs()
        wait(app.buttons["Settings"].firstMatch)
        seen("Settings").last?.tap()
        wait(app.navigationBars["Settings"])
        settle()
    }

    /// On a short screen, or with sync on, Settings is longer than what you see.
    private func reveal(_ label: String, down: Bool = true) -> XCUIElement {
        let b = app.buttons[label]
        for _ in 0..<3 where !(b.exists && b.isHittable) {
            // The window's own frame: on an open iPhone Duo the app's isn't turned.
            let w = app.windows.firstMatch.frame
            let (low, high) = (point(w.minX + w.width * 0.4, w.minY + w.height * 0.85), point(w.minX + w.width * 0.4, w.minY + w.height * 0.45))
            if down { low.press(forDuration: 0.05, thenDragTo: high) } else { high.press(forDuration: 0.05, thenDragTo: low) }
            settle()
        }
        wait(b)
        return b
    }

    /// Each step in its order, the short tour once, then the search field. Sync can be set up later the same way.
    func testWithoutSync() throws {
        try launch("alone", welcomed: false, synced: false, space: nil)
        wait(app.buttons["clean-up"], 40)
        settle()
        shot("setup-1-page")
        app.buttons["clean-up"].tap()
        wait(app.buttons["setup-next"])
        settle()
        shot("setup-2-clean")
        app.buttons["setup-next"].tap()
        wait(app.buttons["Choose What to Bring"])
        settle()
        shot("setup-3-bookmarks")
        app.buttons["Choose What to Bring"].tap()
        wait(app.buttons["Done"])
        settle()
        shot("setup-3-choose")
        app.buttons["Done"].tap()
        until("the bookmarks stayed") { self.app.buttons["setup-skip"].isHittable }
        app.buttons["setup-skip"].tap()
        wait(app.buttons["color-rose"])
        settle()
        shot("setup-4-colors")
        app.buttons["setup-next"].tap()
        wait(app.buttons["Sync Through GitHub"])
        settle()
        shot("setup-5-sync")
        startWithoutSync()
        check(walkTheTour("tour", atLeast: 2).count == 2, "the first tour isn’t the short one")
        wait(app.textFields["address"])
        settle()
        shot("setup-6-search")
        app.terminate()
        try launch("alone", fresh: false, welcomed: false, synced: false, space: nil)
        settle(3)
        check(!tourNext.exists && !app.buttons["clean-up"].exists, "it started over")
        openSettings()
        shot("first-settings")
        reveal("Set Up Sync", down: false).tap()
        wait(app.buttons["Sign In With GitHub"])
        settle()
        shot("first-later")
        // On an iPhone Duo it's beside the page, not in the bar with the title.
        app.buttons["BackButton"].firstMatch.tap()
        reveal("Take the Tour").tap()
        wait(tourNext)
        app.buttons["Skip"].tap()
        until("the tour stayed") { !self.tourNext.exists }
    }

    /// iOS asks once for each install, so on a simulator that already knows there's no step.
    @discardableResult private func allowNotifications() -> Bool {
        guard app.staticTexts["Know when an agent needs you"].waitForExistence(timeout: 5) else { return false }
        settle()
        shot("first-notify")
        app.buttons["Continue"].tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
        wait(allow)
        shot("first-notify-system")
        allow.tap()
        return true
    }

    /// Once agents can reach this phone, setting up asks for notifications before the tour. A folder stands in for sync and iCloud.
    func testAskingForNotifications() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "notify-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        more["VALERIE_AGENT_FOLDER"] = folder.path
        try launch("notify-off", welcomed: false, synced: false, settings: "mobile: { ask_notifications: false }")
        startWithoutSync()
        wait(tourNext)
        app.terminate()
        try launch("notify", welcomed: false, synced: false)
        startWithoutSync()
        let asked = allowNotifications()
        wait(tourNext)
        app.buttons["Skip"].tap()
        openSettings()
        // The row in Settings says what iOS knows, so a step that never came can't pass for one that wasn't needed.
        let never = app.buttons["Notify Me When an Agent Needs Me"]
        for _ in 0..<3 where !never.exists && !app.staticTexts["Agents’ requests"].exists && !app.buttons["Allow Notifications in Settings"].exists { app.swipeUp(); settle() }
        shot("first-notify-settings")
        check(!never.exists, "setting up never asked for notifications")
        if !asked { throw XCTSkip("this simulator was asked before") }
        check(app.staticTexts["Agents’ requests"].exists, "allowed, but Settings doesn’t say so")
    }

    /// A color for the Mobile space while setting up, another one later from Settings, and both are still there after a restart.
    func testPickingColors() throws {
        func color(_ name: String) -> XCUIElement { app.buttons["color-" + name] }
        try launch("colors", welcomed: false, synced: false, space: nil, settings: "mobile: { tour: false }")
        setUp(until: color("rose"))
        check(color("rose").isSelected && app.buttons["color-space-Mobile"].isSelected, "it doesn’t start with the Mobile space")
        settle()
        shot("first-colors")
        check(app.buttons["setup-next"].isHittable, "the way on is off the screen")
        color("ocean").tap()
        until("Ocean wasn’t picked") { color("ocean").isSelected && !color("rose").isSelected }
        app.buttons["color-space-Work"].tap()
        color("sand").tap()
        until("Sand wasn’t picked") { color("sand").isSelected }
        settle()
        shot("first-colors-picked")
        startWithoutSync()
        openSettings()
        shot("first-colors-settings")
        app.terminate()
        try launch("colors", fresh: false, welcomed: false, synced: false, space: nil, settings: "mobile: { tour: false }")
        openSettings()
        app.buttons["Spaces"].firstMatch.tap()
        wait(app.buttons["space-Mobile"])
        app.buttons["space-Mobile"].tap()
        wait(color("ocean"))
        check(color("ocean").isSelected, "the Mobile space lost its color")
        settle()
        shot("space-colors")
        app.navigationBars["Mobile"].buttons.firstMatch.tap()
        wait(app.buttons["space-Work"])
        app.buttons["space-Work"].tap()
        until("the Work space lost its color") { color("sand").isSelected }
        settle()
        shot("space-colors-light")
    }

    /// With `mobile.ask_space_colors: false` there's no step for it.
    func testNoColorStep() throws {
        try launch("plain", welcomed: false, synced: false, settings: "mobile: { ask_space_colors: false, setup: { clean_page: false, bookmarks: false } }")
        wait(app.buttons["Sync Through GitHub"], 40)
        startWithoutSync()
        wait(tourNext)
    }

    /// Without any step there's only the app.
    func testNoSetup() throws {
        try launch("bare", welcomed: false, synced: false, settings: "usage_numbers: { ask_at_setup: false }\nmobile: { tour: false, ask_space_colors: false, ask_notifications: false, ask_default_browser: false, setup: { clean_page: false, bookmarks: false, sync: false, ends_in_search: false } }")
        wait(app.buttons["Search or go to a site"].firstMatch, 40)
        check(!app.textFields["address"].exists, "it searches anyway")
    }

    /// With `mobile.tour: false` you're in right away.
    func testNoTour() throws {
        try launch("quiet", welcomed: false, synced: false, settings: "mobile: { tour: false }")
        startWithoutSync()
        wait(app.textFields["address"])
        settle(3)
        check(!tourNext.exists, "it took the tour anyway")
    }

    func testLargeText() throws {
        try launch("large", welcomed: false, synced: false, arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        wait(app.buttons["clean-up"], 40)
        settle()
        shot("large-page")
        setUp(until: app.buttons["Sync Through GitHub"])
        settle()
        shot("large-sync")
        startWithoutSync()
        walkTheTour("large", atLeast: 2)
    }

    /// With another device's tabs there's a step about them. This space is a light one.
    func testTourWithSync() throws {
        try launch("together", space: "Work")
        openSettings()
        reveal("Take the Tour").tap()
        check(walkTheTour("tour-synced").contains { $0.hasPrefix("Open on ") }, "nothing about the other device")
    }

    @discardableResult private func walkTheTour(_ name: String, atLeast: Int = 4) -> [String] {
        var titles: [String] = []
        wait(tourNext)
        for i in 1...9 {
            settle(1.4)
            shot("\(name)-\(i)")
            let card = app.otherElements["tour"]
            titles.append(card.staticTexts.firstMatch.label)
            check(app.windows.firstMatch.frame.contains(card.frame), "step \(i) is partly off the screen")
            let last = tourNext.label == "Done"
            tourNext.tap()
            if last { break }
        }
        until("the tour stayed") { !self.tourNext.exists }
        XCTAssertGreaterThanOrEqual(titles.count, atLeast)
        XCTAssertEqual(Set(titles).count, titles.count)
        return titles
    }

    /// What a step shows can be tried right there.
    func testTryingTheTour() throws {
        try launch("try", synced: false)
        openSettings()
        reveal("Take the Tour").tap()
        wait(tourNext)
        settle()
        tourNext.tap()
        settle()
        if bar.exists {
            if bar.frame.width > bar.frame.height { drag(bar.at(0.7, 0.5), bar.at(0.2, 0.5)) } else { drag(app.buttons["School"].middle, app.buttons["School"].at(-1.5, 0.5)) }
        } else {
            let a = app.buttons["School"].middle
            drag(a, a.withOffset(CGVector(dx: -110, dy: 0)))
        }
        wait(app.images["Done"])
        shot("tour-tried")
    }
}
