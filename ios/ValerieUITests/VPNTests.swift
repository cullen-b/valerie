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

    /// A page that loads leaves the VPN alone. One that doesn't has a button that runs the space's shortcut and comes back.
    func testShortcutButton() throws {
        let settings = "mobile: {tour: false, vpn: {shortcut_on: No Such Shortcut, shortcut_off: Nor This}}\n"
        try launch("shortcut-button", synced: false, open: ["https://example.com/"], settings: settings)
        let turnOn = app.buttons["vpn-turn-on"]
        for _ in 0..<12 {
            settle(0.5)
            check(app.state == .runningForeground, "it went to the Shortcuts app by itself")
        }
        check(!turnOn.exists, "the button is on a page that loads")
        app.terminate()

        try launch("shortcut-button", synced: false, open: ["https://no-such-site.invalid/"], settings: settings)
        wait(turnOn, 60)
        settle()
        shot("vpn-button-1")
        check(app.state == .runningForeground && app.buttons["Try Again"].exists, "Try Again is gone")
        turnOn.tap()
        let trouble = app.staticTexts["The VPN shortcut didn’t finish. Check its name in Settings, VPN."].firstMatch
        until("no word from the Shortcuts app", 90) { self.app.state == .runningForeground && trouble.exists }
        wait(turnOn)
        openVPN()
        shot("vpn-button-2-settings")
    }

    /// With `shortcut_when: open`, going into a space with a page open runs its shortcut once, and coming back from the Shortcuts app doesn't run it again.
    func testShortcut() throws {
        try launch("shortcut", synced: false, open: ["https://example.com/"], settings: "mobile: {tour: false, vpn: {shortcut_when: open, shortcut_on: No Such Shortcut, shortcut_off: Nor This}}\n")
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
        let on = app.buttons["vpn-on"]
        wait(on)
        settle()
        check(on.label.contains("No Such Shortcut"), "its name isn’t there: \(on.label)")
        shot("vpn-7-space")
    }

    /// "Allow … to share …?" is in no app's list of elements, so its blue button "Always Allow" on an iPhone 17e tells.
    private var iOSAsks: Bool {
        guard let whole = XCUIScreen.main.screenshot().image.cgImage,
              let spot = whole.cropping(to: CGRect(x: Double(whole.width) * 0.15, y: Double(whole.height) * 0.704, width: 1, height: 1)) else { return false }
        var c = [UInt8](repeating: 0, count: 4)
        CGContext(data: &c, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
            .draw(spot, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return c[0] < 60 && c[1] > 90 && c[2] > 220
    }

    /// A Mac's shortcuts are there to pick from, a name can be typed, and the shortcut that comes with the app can be added and lists this device's own.
    func testShortcutList() throws {
        try launch("shortcut-list", settings: nil, mobile: "tour: false") { $0["shortcuts"] = ["Make tea", "DLT VPN ON", "DLT VPN OFF", "Zebra"] }
        settle(3)
        openVPN()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'vpn-space-'")).firstMatch.tap()
        let on = app.buttons["vpn-on"], off = app.buttons["vpn-off"]
        wait(on)
        settle()
        on.tap()
        wait(app.buttons["DLT VPN ON"])
        settle()
        shot("vpn-list-1")
        check(app.buttons["DLT VPN OFF"].frame.minY < app.buttons["Make tea"].frame.minY, "names with VPN aren’t first")
        app.buttons["DLT VPN ON"].tap()
        until("the pick isn’t there", 5) { on.label.contains("DLT VPN ON") }
        off.tap()
        let search = app.searchFields.firstMatch
        wait(search)
        settle()
        search.tap()
        search.typeText("Typed one")
        wait(app.buttons["Use “Typed one”"])
        shot("vpn-list-2")
        app.buttons["Use “Typed one”"].tap()
        until("the typed name isn’t there", 5) { off.label.contains("Typed one") }

        on.tap()
        let add = app.buttons["Add Valerie’s Shortcut"]
        wait(add)
        settle()
        let missing = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'The list didn’t come'")).firstMatch
        // The list leaves out Valerie's own shortcut, but not another copy of it, which gets another name.
        let copy = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Send Shortcuts to Valerie ")).firstMatch
        /// Until the Shortcuts app has been and gone. An open question of iOS would lie over every later test.
        func refresh() {
            app.buttons["Refresh the List"].tap()
            var here = 0
            for _ in 0..<90 where here < 5 {
                settle(1)
                let asks = iOSAsks
                if asks {
                    shot("vpn-list-4-allow")
                    XCUIApplication(bundleIdentifier: "com.apple.springboard").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.704)).tap()
                }
                here = app.state == .runningForeground && !asks ? here + 1 : 0
            }
            check(here == 5, "it didn’t come back from the Shortcuts app")
        }
        // The simulator keeps what an earlier run added.
        refresh()
        print("SHORTCUTS missing at first: \(missing.exists), a copy: \(copy.exists)")
        shot("vpn-list-3")
        for n in 1...2 where !copy.exists {
            add.tap()
            let to = app.cells["Shortcuts"].firstMatch
            wait(to)
            settle(2)
            to.tap()
            let other = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
            let yes = other.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Add Shortcut'")).firstMatch
            wait(yes)
            settle()
            yes.tap()
            settle(3)
            shot("vpn-list-5-added-\(n)")
            let both = other.buttons["Keep Both"].firstMatch
            if both.exists { both.tap() }
            settle(4)
            app.activate()
            settle(2)
            refresh()
            check(!missing.exists, "it’s still missing after it was added")
        }
        check(copy.exists, "this device’s own shortcuts didn’t come")
        check(app.buttons["Make tea"].exists, "the Mac’s are gone")
        shot("vpn-list-6")
    }
}
