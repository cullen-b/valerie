import XCTest

/// Going between pages, tabs and windows. The pages come from the small server in LinkTapTests.
@MainActor final class PageTests: Walk {
    private var site: Site!
    private var tabs: Int { Int(app.buttons["tabs"].firstMatch.label.split(separator: " ").first ?? "") ?? -1 }
    private func shows(_ words: String) -> Bool { app.webViews.staticTexts[words].exists }

    private func begin(_ body: String, open: [String] = ["/"], more: [String: String] = [:], settings: String? = nil) async throws {
        let phone = "<meta name=viewport content='width=device-width'>"
        site = try await Site(main: phone + "<title>First</title><body style='font:24px system-ui;padding:80px 24px'><p>The first page</p>" + body, more: more.mapValues { phone + $0 })
        try launch("pages", synced: false, open: open.map { site.address + $0 }, settings: settings)
        until("the first page didn’t open", 40) { self.shows("The first page") }
        settle(1.5)
    }

    private func askAddress() {
        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1'")).firstMatch.tap()
        wait(app.textFields["address"])
        settle()
    }

    /// The first suggestion is what a tap on it opens; Return on the untouched address loads the page again.
    func testTheFirstSuggestion() async throws {
        try await begin("", open: ["/", "/two"])
        askAddress()
        let rows = app.buttons.matching(NSPredicate(format: "identifier IN {'result', 'best-result'}")), y = app.textFields["address"].frame.midY
        wait(rows.firstMatch)
        let row = rows.allElementsBoundByIndex.min { abs($0.frame.midY - y) < abs($1.frame.midY - y) }!
        row.tap()
        until("the other tab didn’t open", 15) { self.shows("The second page") }
        settle()
        askAddress()
        site.forget()
        app.textFields["address"].typeText("\n")
        until("Return didn’t load the page again", 10) { self.site.asked.contains { $0.path == "/two" } }
        check(shows("The second page"), "Return went somewhere else")
    }

    func testBackFromAPageThatFailed() async throws {
        try await begin("<p><a href='http://localhost:59999/'>A dead link</a></p>")
        app.webViews.links["A dead link"].firstMatch.tap()
        until("no message", 20) { self.app.buttons["Try Again"].exists }
        shot("page-failed")
        check(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'localhost'")).count > 0, "the message is about another site")
        app.buttons["Back"].firstMatch.tap()
        until("Back didn’t show the page you came from") { !self.app.buttons["Try Again"].exists && self.shows("The first page") }
    }

    /// The tab behind was used last, but the page that opened the window is the one that waits for it.
    func testAWindowThatClosesItself() async throws {
        if env["DEVICE"]?.hasPrefix("open") == true { throw XCTSkip("touch paths don’t reach an open iPhone Duo’s inner screen") }
        try await begin("<p><a href='/two'>A link</a></p><p><button onclick=\"window.open('/window')\">Sign in</button></p>",
                        more: ["/window": "<p>The window</p><script>setTimeout(() => window.close(), 2500)</script>"])
        let link = app.webViews.links["A link"].firstMatch.frame
        twoTaps(CGPoint(x: link.midX, y: link.midY))
        until("no tab opened behind", 8) { self.tabs == 2 }
        settle(2)
        app.webViews.buttons["Sign in"].firstMatch.tap()
        until("the window didn’t open", 10) { self.shows("The window") }
        until("the window didn’t close", 10) { !self.shows("The window") }
        settle()
        check(shows("The first page") && tabs == 2, "you aren’t back on the page that opened it: \(tabs) tabs")
    }

    func testAPageWithoutATitle() async throws {
        try await begin("<p><a href='/plain'>A link</a></p>", more: ["/plain": "<p>No title</p>"])
        app.webViews.links["A link"].firstMatch.tap()
        until("the page didn’t open", 10) { self.shows("No title") }
        settle()
        openTabs()
        check(!row("First").exists && row("127.0.0.1").exists, "the tab has the title of the page before it")
    }

    /// Passkeys can't work before Apple's entitlement, so sites must not see them; `on` shows that the page would.
    func testPasskeysAreHidden() async throws {
        let asks = """
        <p id=has></p><p id=got></p><script>
        has.textContent = window.PublicKeyCredential ? 'Passkeys offered' : 'Passkeys hidden';
        if (!window.PublicKeyCredential) navigator.credentials.get({ publicKey: { challenge: new Uint8Array(16) } }).catch(e => { got.textContent = e.name; });
        </script>
        """
        try await begin(asks)
        until("the page was offered passkeys", 10) { self.shows("Passkeys hidden") }
        until("asking for one anyway didn’t end at once", 10) { self.shows("NotSupportedError") }
        try await begin(asks, settings: "passwords: {offer_passkeys: on}")
        until("offer_passkeys: on didn’t offer them", 10) { self.shows("Passkeys offered") }
    }

    /// As AWS does it: the page asks for a passkey and shows an error of its own that explains nothing.
    func testAPasskeyThatCantWorkOffersSafari() async throws {
        let asks = """
        <p><button onclick="ask()">Use a passkey</button></p><p id=got></p><script>
        const ask = mediation => navigator.credentials.get({ mediation, publicKey: { challenge: new Uint8Array(16) } }).catch(e => { got.textContent = e.name; });
        ask('conditional');
        </script>
        """
        try await begin(asks)
        let safari = app.buttons["Open in Safari"]
        until("the page wasn’t refused", 10) { self.shows("NotSupportedError") }
        settle(1)
        check(!safari.exists, "a message before anybody asked for a passkey")
        app.webViews.buttons["Use a passkey"].firstMatch.tap()
        wait(safari)
        check(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Passkeys don’t work'")).count > 0, "no word about passkeys")
        shot("passkey-note")
        safari.tap()
        check(XCUIApplication(bundleIdentifier: "com.apple.mobilesafari").wait(for: .runningForeground, timeout: 20), "Safari didn’t open")
        // Without a tap, as right after a password.
        try await begin(asks.replacingOccurrences(of: "ask('conditional')", with: "setTimeout(ask, 3000)"))
        wait(safari)
        try await begin(asks, settings: "passwords: {passkey_note: false}")
        until("the page didn’t load", 10) { self.shows("NotSupportedError") }
        app.webViews.buttons["Use a passkey"].firstMatch.tap()
        settle(2)
        check(!safari.exists, "a message with the setting off")
    }

    func testUndoBringsBackEveryTab() async throws {
        try await begin("", open: ["/", "/two", "/two"])
        check(tabs == 3, "\(tabs) tabs")
        openTabs()
        clearToday()
        wait(app.buttons["Undo"])
        app.buttons["Undo"].tap()
        settle()
        if sheetOpen { app.buttons["close-tabs"].firstMatch.tap() }
        until("not every tab came back") { self.tabs == 3 }
        until("another tab is on screen", 10) { self.shows("The first page") }
    }
}
