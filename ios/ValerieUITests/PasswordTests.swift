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

    /// As App Store Connect does it: the boxes are in a frame of another site, without a form, and a code comes after the password. The
    /// offer to save has gone by the time that the code is in, so the next page brings it back.
    func testSignsInInAFrameOfAnotherSite() async throws {
        let bar = "mobile: {gestures: {}, bar: {hide_on_scroll: false}}"
        other = try await Site(main: phone + """
        <body style='font:20px system-ui;padding:10px'><div id=a>
        <p><input id=u type=text placeholder=Email style='font-size:20px;width:260px;height:44px'>
        <p><input id=p type=password placeholder=Password style='font-size:20px;width:260px;height:44px'>
        <p><button id=b style='font-size:24px'>Sign in</button></div><p id=o>Lengths 0 and 0</p>
        <script>addEventListener('input', () => { o.textContent = `Lengths ${u.value.length} and ${p.value.length}` })
        b.onclick = () => { a.remove(); o.textContent = 'Wait for the code'; setTimeout(() => parent.postMessage(1, '*'), 14000) }</script>
        """)
        let around = phone + "<title>Around</title><body style='font:24px system-ui;padding:60px 0'><p>Around it</p><iframe src='\(other.address)/' width=360 height=420></iframe><script>onmessage = () => location = '/in'</script>"
        site = try await Site(main: around, more: ["/in": phone + "<title>In</title><body style='font:24px system-ui;padding:90px 20px'><p>You’re in</p><p><a href='/'>Sign out</a></p>"])
        more["VALERIE_LOCK"] = "1"
        try launch("passwords", synced: false, open: [site.address + "/"], settings: "passwords: {save_prompt_seconds: 5}\n" + bar)
        let email = app.webViews.textFields["Email"], secret = app.webViews.secureTextFields["Password"], save = app.buttons["save-login"]
        wait(email, 40)
        email.tap()
        email.typeText("me@example.com")
        secret.tap()
        secret.typeText("a-long-secret")
        app.webViews.buttons["Sign in"].tap()
        wait(save)
        until("the offer never went away", 10) { !save.exists }
        until("not signed in", 20) { self.words["You’re in"].exists }
        wait(save, 4)
        settle(0.6)
        shot("save-after-a-code")
        save.tap()
        until("the offer stayed") { !save.exists }

        app.webViews.links["Sign out"].tap()
        wait(email)
        settle(1.5)
        check(!choice.exists, "offered before a tap")
        email.tap()
        wait(choice)
        settle(0.8)
        shot("login-bar-in-a-frame")
        check(choice.label.contains("me@example.com") && choice.label.contains(other.address), "the bar doesn’t say whose login: " + choice.label)
        choice.tap()
        until("nothing was filled in") { self.words["Lengths 14 and 13"].exists }

        // Turned off, a frame of another site gets nothing.
        try launch("passwords", fresh: false, synced: false, open: [site.address + "/"], settings: "passwords: {in_frames: false}\n" + bar)
        wait(email, 40)
        email.tap()
        settle(2)
        check(!choice.exists, "offered in a frame with that turned off")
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

    /// Apple's list can't be used in a test, so this types into the fields that it would fill.
    func testApplesPasswordsGoIntoThePage() async throws {
        try await begin()
        let secret = app.webViews.secureTextFields["Password"], pick = app.buttons["pick-apples"]
        wait(secret, 40)
        settle(1)
        check(!pick.exists, "offered before a tap")
        secret.tap()
        wait(pick)
        settle(0.8)
        shot("apple-passwords-button")
        pick.tap()
        let name = app.textFields["pick-name"], own = app.secureTextFields["pick-password"]
        wait(own)
        settle(1)
        shot("apple-passwords-sheet")
        name.tap()
        name.typeText("me@example.com")
        own.tap()
        own.typeText("a-long-secret")
        app.buttons["pick-fill"].tap()
        until("nothing was filled in") { self.words["Lengths 14 and 13"].exists }
        until("the sheet stayed") { !own.exists }
        try launch("passwords", fresh: false, synced: false, open: [site.address + "/"], settings: "mobile: {passwords: {apple_button: false}}")
        wait(secret, 40)
        secret.tap()
        settle(2)
        check(!pick.exists, "offered though it's turned off")
    }

    /// Valerie among the system's AutoFill apps: turned on, and then the extension gives a saved login to a sign-in field that isn't a page's.
    func testFillsThroughTheSystem() async throws {
        try await begin()
        signIn()
        wait(app.buttons["save-login"])
        app.buttons["save-login"].tap()
        openList()
        let on = app.buttons["autofill-turn-on"], system = XCUIApplication(bundleIdentifier: "com.apple.springboard"), settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        wait(on)
        settle(0.6)
        shot("autofill-off")
        on.tap()
        settle(4)
        shot("autofill-asks")
        let yes = system.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Turn On' OR label == 'Allow'")).firstMatch
        if yes.exists { yes.tap() } else {
            if !settings.wait(for: .runningForeground, timeout: 10) { on.tap() }
            let mine = settings.switches.matching(NSPredicate(format: "label CONTAINS 'Valerie'")).firstMatch
            guard mine.waitForExistence(timeout: 30) else { print(settings.debugDescription); return XCTFail("Valerie isn’t in the system’s AutoFill settings") }
            // It stays on from an earlier try.
            if mine.value as? String != "1" { mine.switches.firstMatch.exists ? mine.switches.firstMatch.tap() : mine.tap() }
            settle(2)
            shot("autofill-settings")
            app.activate()
        }
        settle(2)
        let note = FileManager.default.temporaryDirectory.appending(path: "autofill-\(UUID().uuidString)")
        more["VALERIE_AUTOFILL"] = note.path
        try launch("passwords", fresh: false, synced: false, open: [other.address + "/"])
        let secret = app.webViews.secureTextFields["Password"], pick = app.buttons["pick-apples"]
        wait(secret, 40)
        settle(2)
        print("AUTOFILL:", (try? String(contentsOf: note, encoding: .utf8)) ?? "nothing")
        secret.tap()
        wait(pick)
        pick.tap()
        wait(app.secureTextFields["pick-password"])
        settle(2)
        shot("autofill-keyboard")
        // The key above the letters isn't among the app's elements.
        app.windows.firstMatch.at(0.5, 0.641).tap()
        settle(2)
        shot("autofill-which")
        let valerie = [app, system].map { $0.buttons["Valerie"].firstMatch }.first { $0.exists }
        if let valerie { valerie.tap() } else { app.windows.firstMatch.at(0.5, 0.509).tap() }
        settle(4)
        shot("autofill-extension")
        let extensions = XCUIApplication(bundleIdentifier: "dev.valerie.browser.autofill")
        let choice = app.buttons["autofill-choice"].firstMatch, there = system.buttons["autofill-choice"].firstMatch
        until("the extension shows no login", 15) { choice.exists || there.exists || extensions.buttons["autofill-choice"].firstMatch.exists }
        (choice.exists ? choice : there.exists ? there : extensions.buttons["autofill-choice"].firstMatch).tap()
        until("nothing came back") { self.app.buttons["pick-fill"].exists && self.app.buttons["pick-fill"].isEnabled }
        settle(1)
        shot("autofill-came-back")
        print("CAME BACK:", app.textFields["pick-name"].value ?? "-", app.secureTextFields["pick-password"].value ?? "-")
        app.buttons["pick-fill"].tap()
        settle(3)
        shot("autofill-filled")
        print("PAGE:", words.allElementsBoundByIndex.map(\.label))
        until("nothing was filled in") { self.words["Lengths 14 and 13"].exists }
    }

    private func passwordsLink() -> XCUIElement {
        let link = app.buttons["Passwords"].firstMatch
        // A row that only peeks over the edge takes no tap.
        for _ in 0..<5 where !(link.exists && link.isHittable && link.frame.maxY < app.windows.firstMatch.frame.maxY - 40) { app.windows.firstMatch.at(0.5, 0.8).press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.at(0.5, 0.4)); settle() }
        return link
    }

    private func openList() {
        openAllSettings()
        passwordsLink().tap()
        wait(app.navigationBars["Passwords"])
    }
}
