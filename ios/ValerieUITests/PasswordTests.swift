import XCTest

/// Saved passwords: offered after a sign-in, filled in after a tap, and only on their own site. VALERIE_LOCK stands in for Face ID.
@MainActor final class PasswordTests: Walk {
    private var site: Site!, other: Site!
    private let phone = "<meta name=viewport content='width=device-width'>"
    private var choice: XCUIElement { app.buttons["login-choice"].firstMatch }
    private var words: XCUIElementQuery { app.webViews.staticTexts }

    /// Says how much is in each box, so a test can tell without reading a password.
    private func form(_ to: String) -> String {
        phone + """
        <title>Sign in</title><body style='font:20px system-ui;padding:90px 20px'><form method=post action='\(to)'>
        <p><input id=u type=email name=email placeholder=Email style='font-size:20px;width:260px;height:44px'>
        <p><input id=p type=password name=password placeholder=Password style='font-size:20px;width:260px;height:44px'>
        <p><button style='font-size:24px'>Sign in</button></form><p id=o>Lengths 0 and 0</p>
        <script>addEventListener('input', () => { o.textContent = `Lengths ${u.value.length} and ${p.value.length}` })</script>
        """
    }

    private func begin(_ at: String = "/", fresh: Bool = true, settings: String? = nil) async throws {
        if fresh {
            other = try await Site(main: form("/two"))
            site = try await Site(main: form("/in"), more: ["/in": phone + "<title>In</title><body style='font:24px system-ui;padding:90px 20px'><p>You’re in</p><p><a href='/'>Sign out</a></p><p><a href='\(other.address)/'>Another site</a></p><p><a href='/framed'>A frame</a></p>",
                                                            "/framed": phone + "<title>Framed</title><body style='font:24px system-ui;padding:60px 0'><p>Around it</p><iframe src='\(other.address)/' width=360 height=420></iframe>"])
        }
        if more["VALERIE_LOCK"] == nil { more["VALERIE_LOCK"] = "1" }
        try launch("passwords", fresh: fresh, synced: false, open: fresh ? [site.address + at] : [], settings: settings)
    }

    private func signIn(_ name: String = "me@example.com", _ password: String = "a-long-secret") {
        let email = app.webViews.textFields["Email"], secret = app.webViews.secureTextFields["Password"]
        wait(email, 40)
        email.tap()
        email.typeText(name)
        secret.tap()
        secret.typeText(password)
        app.webViews.buttons["Sign in"].tap()
        until("not signed in", 20) { self.words["You’re in"].exists }
    }

    func testSavesThenFillsAfterATap() async throws {
        try await begin()
        signIn()
        wait(app.buttons["save-login"])
        settle(0.6)
        shot("save-password")
        app.buttons["save-login"].tap()
        until("the offer stayed") { !self.app.buttons["save-login"].exists }

        app.webViews.links["Sign out"].tap()
        let secret = app.webViews.secureTextFields["Password"]
        wait(secret)
        settle(1.5)
        check(!choice.exists, "offered before a tap")
        secret.tap()
        wait(choice)
        settle(0.8)
        shot("login-bar")
        check(choice.label.contains("me@example.com"), choice.label)
        check(words["Lengths 0 and 0"].exists, "filled in without being asked")
        choice.tap()
        until("nothing was filled in") { self.words["Lengths 14 and 13"].exists }
        until("the bar stayed") { !self.choice.exists }

        // Saved already, so there's nothing to ask.
        app.webViews.buttons["Sign in"].tap()
        until("not signed in", 20) { self.words["You’re in"].exists }
        settle(2)
        check(!app.buttons["save-login"].exists, "asks to save what's saved")

        // Another site: neither on its own page nor in a frame.
        app.webViews.links["A frame"].tap()
        until("no frame") { self.words["Around it"].exists && secret.exists }
        settle(1)
        secret.tap()
        settle(2)
        check(!choice.exists, "offered in a frame of another site")
        shot("frame-of-another-site")
        try launch("passwords", fresh: false, synced: false, open: [other.address + "/"])
        wait(secret, 40)
        secret.tap()
        settle(2)
        check(!choice.exists, "offered on another site")
    }

    func testNothingWithoutFaceID() async throws {
        try await begin()
        signIn()
        wait(app.buttons["save-login"])
        app.buttons["save-login"].tap()
        more["VALERIE_LOCK"] = "no"
        try launch("passwords", fresh: false, synced: false, open: [site.address + "/"], settings: "mobile: {gestures: {}, bar: {hide_on_scroll: false}}")
        let secret = app.webViews.secureTextFields["Password"]
        wait(secret, 40)
        secret.tap()
        wait(choice)
        settle(0.8)
        choice.tap()
        settle(1.5)
        check(words["Lengths 0 and 0"].exists, "filled in without Face ID")
        // The keyboard covers the bar.
        try launch("passwords", fresh: false, synced: false)
        openList()
        wait(app.buttons["unlock-passwords"])
        check(!app.staticTexts["me@example.com"].exists, "the list shows without Face ID")
        shot("passwords-locked")
    }

    func testNeverAndPrivateTabs() async throws {
        try await begin()
        signIn()
        wait(app.buttons["save-login-more"])
        app.buttons["save-login-more"].tap()
        wait(app.buttons["Never for This Site"])
        app.buttons["Never for This Site"].tap()
        app.webViews.links["Sign out"].tap()
        signIn("you@example.com")
        settle(2)
        check(!app.buttons["save-login"].exists, "asks after Never")
        app.buttons["tabs"].press(forDuration: 1)
        app.buttons["New Private Tab"].tap()
        wait(app.textFields["address"])
        app.textFields["address"].typeText(other.address + "/\n")
        let email = app.webViews.textFields["Email"], secret = app.webViews.secureTextFields["Password"]
        wait(email)
        email.tap()
        email.typeText("me@example.com")
        secret.tap()
        secret.typeText("private")
        app.webViews.buttons["Sign in"].tap()
        until("not signed in", 20) { self.words["The second page"].exists }
        settle(2)
        check(!app.buttons["save-login"].exists, "asks in a private tab")
    }

    func testTheList() async throws {
        try await begin()
        openList()
        wait(app.buttons["add-password"])
        until("the list stayed locked") { self.app.buttons["add-password"].isEnabled }
        app.buttons["add-password"].tap()
        wait(app.textFields["login-site"])
        app.textFields["login-site"].tap()
        app.textFields["login-site"].typeText("example.com")
        app.textFields["login-name"].tap()
        app.textFields["login-name"].typeText("me")
        app.buttons["generate-password"].tap()
        settle(0.5)
        shot("new-password")
        app.navigationBars["New Password"].buttons["Save"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'example.com'")).firstMatch
        wait(row)
        settle(0.8)
        shot("passwords")
        row.tap()
        wait(app.buttons["show-password"])
        check(app.buttons["login-password"].exists, "no password row")
        app.buttons["show-password"].tap()
        settle(0.5)
        shot("password")
        app.buttons["Delete"].tap()
        let sure = app.buttons.matching(NSPredicate(format: "label == 'Delete'"))
        until("it didn’t ask") { sure.count > 1 || self.app.staticTexts["Delete this password?"].exists }
        settle(0.5)
        sure.allElementsBoundByIndex.last { $0.isHittable }?.tap()
        wait(app.staticTexts["Passwords you save show up here."])
    }

    /// The list locks when you go back to Settings, and an editor behind the lock can't be used. "yes,no": the second look isn't yours.
    func testLocksWhenYouLeave() async throws {
        more["VALERIE_LOCK"] = "yes,no"
        try await begin()
        openList()
        until("the list stayed locked") { self.app.buttons["add-password"].isEnabled }
        app.navigationBars["Passwords"].buttons.firstMatch.tap()
        wait(app.navigationBars["Settings"])
        settle()
        passwordsLink().tap()
        wait(app.buttons["unlock-passwords"])
        check(!app.buttons["add-password"].exists || !app.buttons["add-password"].isEnabled, "the list was still open")

        // The same from an editor, when you leave the app.
        try launch("passwords", fresh: false, synced: false)
        openList()
        until("the list stayed locked") { self.app.buttons["add-password"].isEnabled }
        app.buttons["add-password"].tap()
        wait(app.textFields["login-site"])
        app.buttons["generate-password"].tap()
        wait(app.textFields["login-secret"])
        app.textFields["login-secret"].tap()
        XCUIDevice.shared.press(.home)
        settle(2)
        app.activate()
        wait(app.buttons["unlock-passwords"].firstMatch)
        settle()
        shot("editor-locked")
        check(app.keyboards.count == 0, "the keyboard still types into the editor")
        check(!app.textFields["login-secret"].exists, "the password shows behind the lock")
        check(!app.navigationBars["New Password"].buttons["Save"].isEnabled, "it can be saved while locked")
    }

    /// Anybody who can write the settings could turn Face ID off, so that waits for your yes on this device.
    func testFaceIDStaysUntilYouAgree() async throws {
        let off = "mobile: {passwords: {face_id: false}}"
        more["VALERIE_LOCK"] = "no"
        try await begin(settings: off)
        openList()
        wait(app.buttons["unlock-passwords"])
        more["VALERIE_LOCK"] = "yes"
        try launch("passwords", fresh: false, synced: false, settings: off)
        openList()
        wait(app.buttons["stop-asking"])
        shot("stop-asking")
        app.buttons["stop-asking"].tap()
        until("it still offers that") { !self.app.buttons["stop-asking"].exists }
        settle()
        more["VALERIE_LOCK"] = "no"
        try launch("passwords", fresh: false, synced: false, settings: off)
        openList()
        until("it asks after you agreed") { self.app.buttons["add-password"].isEnabled }
    }

    /// fixtures/rust-key.json, as FirstRunTests has it.
    private static let keyFile = """
    {"version": 1, "kdf": "argon2id", "m_kib": 65536, "t": 3, "p": 1, "salt": "4ed13f037b1aebcb6b9547450b5eb23a",
     "check": "564c52317c1b24cee41a5044a83a346d456dc3d3e4c5c1c5a4aae03c7cd6bed7d608121aed1d071c29aa5e36b09bb594ee04580a9947a626342f05ad"}
    """

    /// Passwords saved here don't go to a repo that's new to them before you agree.
    func testAnotherRepoAsksFirst() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "another-repo"), devices = folder.appending(path: "devices")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: devices, withIntermediateDirectories: true)
        try Data(Self.keyFile.utf8).write(to: folder.appending(path: "sync-key.json"))
        func sent() -> Bool { (try? FileManager.default.contentsOfDirectory(atPath: devices.path))?.contains { $0.hasSuffix(".passwords.enc") } == true }
        func tabsWent() -> Bool { (try? FileManager.default.contentsOfDirectory(atPath: devices.path))?.contains { $0.hasSuffix(".json.enc") } == true }

        try await begin()
        signIn()
        wait(app.buttons["save-login"])
        app.buttons["save-login"].tap()
        until("the offer stayed") { !self.app.buttons["save-login"].exists }
        more["VALERIE_SYNC_FOLDER"] = folder.path
        more["VALERIE_LOCK"] = "yes"
        try launch("passwords", fresh: false, synced: false)
        let ask = app.alerts["Sync your saved passwords?"]
        // The phone remembers the passphrase's key if another test unlocked this repo before.
        if !ask.waitForExistence(timeout: 8) {
            openAllSettings()
            wait(app.buttons["Enter Passphrase"])
            app.buttons["Enter Passphrase"].tap()
            wait(app.secureTextFields["Passphrase"])
            app.secureTextFields["Passphrase"].tap()
            app.secureTextFields["Passphrase"].typeText("correct horse battery staple\n")
        }
        wait(ask, 30)
        shot("sync-passwords")
        check(tabsWent() && !sent(), "the passwords went before you agreed, or the tabs didn’t")
        ask.buttons["Not Now"].tap()
        settle(2)
        check(!sent(), "the passwords went after a no")

        // Asked once; after that the list has a button for it.
        try launch("passwords", fresh: false, synced: false)
        openList()
        wait(app.buttons["sync-passwords"], 30)
        check(!ask.exists, "asks again after a no")
        shot("sync-passwords-later")
        app.buttons["sync-passwords"].tap()
        until("the passwords never went", 20) { sent() }
        until("the button stayed") { !self.app.buttons["sync-passwords"].exists }
    }

    private func passwordsLink() -> XCUIElement {
        let link = app.buttons["Passwords"].firstMatch
        for _ in 0..<5 where !(link.exists && link.isHittable) { app.windows.firstMatch.at(0.5, 0.8).press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.at(0.5, 0.4)); settle() }
        return link
    }

    private func openList() {
        openAllSettings()
        passwordsLink().tap()
        wait(app.navigationBars["Passwords"])
    }
}
import XCTest

/// Saved passwords: offered after a sign-in, filled in after a tap, and only on their own site. VALERIE_LOCK stands in for Face ID.
@MainActor final class PasswordTests: Walk {
    private var site: Site!, other: Site!
    private let phone = "<meta name=viewport content='width=device-width'>"
    private var choice: XCUIElement { app.buttons["login-choice"].firstMatch }
    private var words: XCUIElementQuery { app.webViews.staticTexts }

    /// Says how much is in each box, so a test can tell without reading a password.
    private func form(_ to: String) -> String {
        phone + """
        <title>Sign in</title><body style='font:20px system-ui;padding:90px 20px'><form method=post action='\(to)'>
        <p><input id=u type=email name=email placeholder=Email style='font-size:20px;width:260px;height:44px'>
        <p><input id=p type=password name=password placeholder=Password style='font-size:20px;width:260px;height:44px'>
        <p><button style='font-size:24px'>Sign in</button></form><p id=o>Lengths 0 and 0</p>
        <script>addEventListener('input', () => { o.textContent = `Lengths ${u.value.length} and ${p.value.length}` })</script>
        """
    }

    private func begin(_ at: String = "/", fresh: Bool = true, settings: String? = nil) async throws {
        if fresh {
            other = try await Site(main: form("/two"))
            site = try await Site(main: form("/in"), more: ["/in": phone + "<title>In</title><body style='font:24px system-ui;padding:90px 20px'><p>You’re in</p><p><a href='/'>Sign out</a></p><p><a href='\(other.address)/'>Another site</a></p><p><a href='/framed'>A frame</a></p>",
                                                            "/framed": phone + "<title>Framed</title><body style='font:24px system-ui;padding:60px 0'><p>Around it</p><iframe src='\(other.address)/' width=360 height=420></iframe>"])
        }
        if more["VALERIE_LOCK"] == nil { more["VALERIE_LOCK"] = "1" }
        try launch("passwords", fresh: fresh, synced: false, open: fresh ? [site.address + at] : [], settings: settings)
    }

    private func signIn(_ name: String = "me@example.com", _ password: String = "a-long-secret") {
        let email = app.webViews.textFields["Email"], secret = app.webViews.secureTextFields["Password"]
        wait(email, 40)
        email.tap()
        email.typeText(name)
        secret.tap()
        secret.typeText(password)
        app.webViews.buttons["Sign in"].tap()
        until("not signed in", 20) { self.words["You’re in"].exists }
    }

    func testSavesThenFillsAfterATap() async throws {
        try await begin()
        signIn()
        wait(app.buttons["save-login"])
        settle(0.6)
        shot("save-password")
        app.buttons["save-login"].tap()
        until("the offer stayed") { !self.app.buttons["save-login"].exists }

        app.webViews.links["Sign out"].tap()
        let secret = app.webViews.secureTextFields["Password"]
        wait(secret)
        settle(1.5)
        check(!choice.exists, "offered before a tap")
        secret.tap()
        wait(choice)
        settle(0.8)
        shot("login-bar")
        check(choice.label.contains("me@example.com"), choice.label)
        check(words["Lengths 0 and 0"].exists, "filled in without being asked")
        choice.tap()
        until("nothing was filled in") { self.words["Lengths 14 and 13"].exists }
        until("the bar stayed") { !self.choice.exists }

        // Saved already, so there's nothing to ask.
        app.webViews.buttons["Sign in"].tap()
        until("not signed in", 20) { self.words["You’re in"].exists }
        settle(2)
        check(!app.buttons["save-login"].exists, "asks to save what's saved")

        // Another site: neither on its own page nor in a frame.
        app.webViews.links["A frame"].tap()
        until("no frame") { self.words["Around it"].exists && secret.exists }
        settle(1)
        secret.tap()
        settle(2)
        check(!choice.exists, "offered in a frame of another site")
        shot("frame-of-another-site")
        try launch("passwords", fresh: false, synced: false, open: [other.address + "/"])
        wait(secret, 40)
        secret.tap()
        settle(2)
        check(!choice.exists, "offered on another site")
    }

    func testNothingWithoutFaceID() async throws {
        try await begin()
        signIn()
        wait(app.buttons["save-login"])
        app.buttons["save-login"].tap()
        more["VALERIE_LOCK"] = "no"
        try launch("passwords", fresh: false, synced: false, open: [site.address + "/"], settings: "mobile: {gestures: {}, bar: {hide_on_scroll: false}}")
        let secret = app.webViews.secureTextFields["Password"]
        wait(secret, 40)
        secret.tap()
        wait(choice)
        settle(0.8)
        choice.tap()
        settle(1.5)
        check(words["Lengths 0 and 0"].exists, "filled in without Face ID")
        openList()
        wait(app.buttons["unlock-passwords"])
        check(!app.staticTexts["me@example.com"].exists, "the list shows without Face ID")
        shot("passwords-locked")
    }

    func testNeverAndPrivateTabs() async throws {
        try await begin()
        signIn()
        wait(app.buttons["save-login-more"])
        app.buttons["save-login-more"].tap()
        wait(app.buttons["Never for This Site"])
        app.buttons["Never for This Site"].tap()
        app.webViews.links["Sign out"].tap()
        signIn("you@example.com")
        settle(2)
        check(!app.buttons["save-login"].exists, "asks after Never")
        app.buttons["tabs"].press(forDuration: 1)
        app.buttons["New Private Tab"].tap()
        wait(app.textFields["address"])
        app.textFields["address"].typeText(other.address + "/\n")
        let email = app.webViews.textFields["Email"], secret = app.webViews.secureTextFields["Password"]
        wait(email)
        email.tap()
        email.typeText("me")
        secret.tap()
        secret.typeText("private")
        app.webViews.buttons["Sign in"].tap()
        until("not signed in", 20) { self.words["The second page"].exists }
        settle(2)
        check(!app.buttons["save-login"].exists, "asks in a private tab")
    }

    func testTheList() async throws {
        try await begin()
        openList()
        wait(app.buttons["add-password"])
        until("the list stayed locked") { self.app.buttons["add-password"].isEnabled }
        app.buttons["add-password"].tap()
        wait(app.textFields["login-site"])
        app.textFields["login-site"].tap()
        app.textFields["login-site"].typeText("example.com")
        app.textFields["login-name"].tap()
        app.textFields["login-name"].typeText("me")
        app.buttons["generate-password"].tap()
        settle(0.5)
        shot("new-password")
        app.navigationBars["New Password"].buttons["Save"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'example.com'")).firstMatch
        wait(row)
        settle(0.8)
        shot("passwords")
        row.tap()
        wait(app.buttons["show-password"])
        check(app.buttons["login-password"].exists, "no password row")
        app.buttons["show-password"].tap()
        settle(0.5)
        shot("password")
        app.buttons["Delete"].tap()
        let sure = app.buttons.matching(NSPredicate(format: "label == 'Delete'"))
        until("it didn’t ask") { sure.count > 1 || self.app.staticTexts["Delete this password?"].exists }
        settle(0.5)
        sure.allElementsBoundByIndex.last { $0.isHittable }?.tap()
        wait(app.staticTexts["Passwords you save show up here."])
    }

    /// The list locks when you go back to Settings, and an editor behind the lock can't be used. "yes,no": the second look isn't yours.
    func testLocksWhenYouLeave() async throws {
        more["VALERIE_LOCK"] = "yes,no"
        try await begin()
        openList()
        until("the list stayed locked") { self.app.buttons["add-password"].isEnabled }
        app.navigationBars["Passwords"].buttons.firstMatch.tap()
        wait(app.navigationBars["Settings"])
        settle()
        passwordsLink().tap()
        wait(app.buttons["unlock-passwords"])
        check(!app.buttons["add-password"].isEnabled, "the list was still open")

        // The same from an editor, when you leave the app.
        try launch("passwords", fresh: false, synced: false)
        openList()
        until("the list stayed locked") { self.app.buttons["add-password"].isEnabled }
        app.buttons["add-password"].tap()
        wait(app.textFields["login-site"])
        app.buttons["generate-password"].tap()
        wait(app.textFields["login-secret"])
        app.textFields["login-secret"].tap()
        XCUIDevice.shared.press(.home)
        settle(2)
        app.activate()
        wait(app.buttons["unlock-passwords"].firstMatch)
        settle()
        shot("editor-locked")
        check(app.keyboards.count == 0, "the keyboard still types into the editor")
        check(!app.textFields["login-secret"].exists, "the password shows behind the lock")
        check(!app.navigationBars["New Password"].buttons["Save"].isEnabled, "it can be saved while locked")
    }

    /// Anybody who can write the settings could turn Face ID off, so that waits for your yes on this device.
    func testFaceIDStaysUntilYouAgree() async throws {
        let off = "mobile: {passwords: {face_id: false}}"
        more["VALERIE_LOCK"] = "no"
        try await begin(settings: off)
        openList()
        wait(app.buttons["unlock-passwords"])
        more["VALERIE_LOCK"] = "yes"
        try launch("passwords", fresh: false, synced: false, settings: off)
        openList()
        wait(app.buttons["stop-asking"])
        shot("stop-asking")
        app.buttons["stop-asking"].tap()
        until("it still offers that") { !self.app.buttons["stop-asking"].exists }
        settle()
        more["VALERIE_LOCK"] = "no"
        try launch("passwords", fresh: false, synced: false, settings: off)
        openList()
        until("it asks after you agreed") { self.app.buttons["add-password"].isEnabled }
    }

    /// fixtures/rust-key.json, as FirstRunTests has it.
    private static let keyFile = """
    {"version": 1, "kdf": "argon2id", "m_kib": 65536, "t": 3, "p": 1, "salt": "4ed13f037b1aebcb6b9547450b5eb23a",
     "check": "564c52317c1b24cee41a5044a83a346d456dc3d3e4c5c1c5a4aae03c7cd6bed7d608121aed1d071c29aa5e36b09bb594ee04580a9947a626342f05ad"}
    """

    /// Passwords saved here don't go to a repo that's new to them before you agree.
    func testAnotherRepoAsksFirst() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "another-repo"), devices = folder.appending(path: "devices")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: devices, withIntermediateDirectories: true)
        try Data(Self.keyFile.utf8).write(to: folder.appending(path: "sync-key.json"))
        func sent() -> Bool { (try? FileManager.default.contentsOfDirectory(atPath: devices.path))?.contains { $0.hasSuffix(".passwords.enc") } == true }
        func tabsWent() -> Bool { (try? FileManager.default.contentsOfDirectory(atPath: devices.path))?.contains { $0.hasSuffix(".json.enc") } == true }

        try await begin()
        signIn()
        wait(app.buttons["save-login"])
        app.buttons["save-login"].tap()
        until("the offer stayed") { !self.app.buttons["save-login"].exists }
        more["VALERIE_SYNC_FOLDER"] = folder.path
        more["VALERIE_LOCK"] = "yes"
        try launch("passwords", fresh: false, synced: false)
        let ask = app.alerts["Sync your saved passwords?"]
        // The phone remembers the passphrase's key if another test unlocked this repo before.
        if !ask.waitForExistence(timeout: 8) {
            openSettings()
            wait(app.buttons["Enter Passphrase"])
            app.buttons["Enter Passphrase"].tap()
            wait(app.secureTextFields["Passphrase"])
            app.secureTextFields["Passphrase"].tap()
            app.secureTextFields["Passphrase"].typeText("correct horse battery staple\n")
        }
        wait(ask, 30)
        shot("sync-passwords")
        check(tabsWent() && !sent(), "the passwords went before you agreed, or the tabs didn’t")
        ask.buttons["Not Now"].tap()
        settle(2)
        check(!sent(), "the passwords went after a no")

        // Asked once; after that the list has a button for it.
        try launch("passwords", fresh: false, synced: false)
        openList()
        wait(app.buttons["sync-passwords"], 30)
        check(!ask.exists, "asks again after a no")
        shot("sync-passwords-later")
        app.buttons["sync-passwords"].tap()
        until("the passwords never went", 20) { sent() }
        until("the button stayed") { !self.app.buttons["sync-passwords"].exists }
    }

    private func openSettings() {
        openTabs()
        app.buttons["Settings"].firstMatch.tap()
        wait(app.navigationBars["Settings"])
        settle()
    }

    private func passwordsLink() -> XCUIElement {
        let link = app.buttons["Passwords"].firstMatch
        for _ in 0..<5 where !(link.exists && link.isHittable) { app.windows.firstMatch.at(0.5, 0.8).press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.at(0.5, 0.4)); settle() }
        return link
    }

    private func openList() {
        openSettings()
        passwordsLink().tap()
        wait(app.navigationBars["Passwords"])
    }
}
