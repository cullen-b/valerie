import XCTest

/// Tailscale inside Valerie, on a pretend tailnet (`ios/vpn/testnet`) with its address in TEST_RUNNER_TAILNET, and shortcuts for other VPNs.
@MainActor final class VPNTests: Walk {
    private let page = "http://desk.test-net.ts.net/"
    private var hello: XCUIElement { app.webViews.staticTexts["Hello from desk.test-net.ts.net"].firstMatch }

    private func says(_ status: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label ENDSWITH %@ OR value ENDSWITH %@", status, status)).firstMatch }

    private func openVPN() {
        openTabs()
        wait(app.buttons["Settings"].firstMatch)
        app.buttons.matching(identifier: "Settings").allElementsBoundByIndex.last { $0.isHittable }?.tap()
        wait(app.navigationBars["Settings"])
        settle()
        let link = app.buttons["VPN"].firstMatch
        for _ in 0..<4 where !(link.exists && link.isHittable) { app.swipeUp(velocity: .slow); settle(0.6) }
        link.tap()
        wait(app.navigationBars["VPN"])
        settle()
    }

    /// A tailnet's page doesn't open, signing in from there opens it, and after the next start a link connects by itself.
    func testTailscale() throws {
        guard let control = env["TAILNET"] else { throw XCTSkip("no test network") }
        let settings = "mobile: {tour: false, vpn: {tailscale: {control_url: '\(control)', name: Test Phone}}}\n"
        // The keychain outlives a fresh start, so every run has a name of its own.
        let me = "vpn-\(Int(Date().timeIntervalSince1970))"
        try launch(me, synced: false, open: [page], settings: settings)
        let setUp = app.buttons["Set Up Tailscale in Valerie"]
        wait(setUp, 60)
        shot("vpn-1-problem")
        setUp.tap()
        let join = app.webViews.links["Join the test network"].firstMatch
        wait(join, 30)
        shot("vpn-2-sign-in")
        join.tap()
        wait(hello, 30)
        settle()
        shot("vpn-3-page")
        openVPN()
        wait(says("Connected"), 5)
        shot("vpn-4-settings")
        app.terminate()

        try launch(me, fresh: false, synced: false, open: [page + "?again"], settings: settings)
        let began = Date()
        wait(hello, 30)
        print("VPN a link opened \(Date().timeIntervalSince(began)) s after the start")

        // Long enough for iOS to stop the app and close its connections.
        XCUIDevice.shared.press(.home)
        settle(30)
        app.activate()
        settle(2)
        openVPN()
        wait(says("Connected"), 20)
        app.buttons["Disconnect"].tap()
        wait(says("Not connected"))
        shot("vpn-8-off")
    }

    /// Going into a space with a page open runs its shortcut once, and coming back from the Shortcuts app doesn't run it again.
    func testShortcut() throws {
        try launch("shortcut", synced: false, open: ["https://example.com/"], settings: "mobile: {tour: false, vpn: {shortcut_on: No Such Shortcut, shortcut_off: Nor This}}\n")
        let trouble = app.staticTexts["The VPN shortcut didn’t finish. Check its name in Settings, VPN."].firstMatch
        // Its first start on a new device is slow.
        until("no word from the Shortcuts app", 90) { self.app.state == .runningForeground && trouble.exists }
        shot("vpn-5-back")
        for _ in 0..<16 {
            settle(0.5)
            check(app.state == .runningForeground, "it went to the Shortcuts app again")
        }
        openVPN()
        shot("vpn-6-spaces")
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'vpn-space-'")).firstMatch.tap()
        let on = app.textFields["vpn-on"]
        wait(on)
        settle()
        check(on.value as? String == "No Such Shortcut", "its name isn’t there: \(on.value ?? "")")
        shot("vpn-7-space")
    }
}
