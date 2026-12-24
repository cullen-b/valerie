import XCTest

/// Links and pages that come from outside the app.
@MainActor final class OutsideTests: Walk {
    private var site: Site!
    private var words: XCUIElementQuery { app.webViews.staticTexts }
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    private func begin() async throws {
        site = try await Site(main: "<meta name=viewport content='width=device-width'><title>First</title><body style='font:24px system-ui;padding:80px 24px'><p>The first page</p>")
        try launch("outside", synced: false, open: [site.address + "/"])
        until("the page didn’t open", 40) { self.words["The first page"].exists }
    }

    private func link(_ address: String) {
        XCUIDevice.shared.system.open(URL(string: address)!)
        let ask = springboard.buttons["Open"]
        if ask.waitForExistence(timeout: 2) { ask.tap() }
        settle(1)
        check(app.wait(for: .runningForeground, timeout: 10), "Valerie isn’t in front after \(address)")
    }

    func testLinksOpenTheRightScreen() async throws {
        try await begin()
        link("valerie://open?url=" + site.address.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! + "%2Ftwo")
        until("the link’s page didn’t open", 20) { self.words["The second page"].exists }

        // None of these may change anything.
        let tabs = app.buttons["tabs"].label
        let alerts = app.alerts.count
        if alerts > 0 { print("ALERT before any bad link:", app.alerts.firstMatch.debugDescription) }
        for bad in ["valerie://open?url=javascript%3Aalert(1)", "valerie://open?url=file%3A%2F%2F%2Fetc%2Fpasswd", "valerie://settings", "valerie://search?q=x", "valerie://run?cmd=close_tab"] {
            link(bad)
            until("the page went away after \(bad)") { self.words["The second page"].exists }
            check(app.alerts.count == alerts, "\(app.alerts.count) messages after \(bad), \(alerts) before: \(app.alerts.firstMatch.debugDescription)")
            check(!app.textFields["address"].exists, "the search field after \(bad)")
            check(!app.navigationBars.firstMatch.exists, "a sheet after \(bad)")
            check(app.buttons["tabs"].label == tabs, "\(app.buttons["tabs"].label) after \(bad), not \(tabs)")
        }

        link("valerie://search")
        wait(app.textFields["address"])
        shot("link-search")

        link("valerie://reading-list")
        wait(app.navigationBars["Reading List"])
        check(!app.textFields["address"].exists, "the search field stayed over the reading list")

        link("valerie://new-tab")
        until("the start page didn’t come") { !self.words["The second page"].exists && !self.app.navigationBars.firstMatch.exists }
        check(currentSpace == "Personal", "another space: \(currentSpace)")
        shot("link-new-tab")

        link("valerie://private-tab")
        wait(app.textFields["address"])
        shot("link-private-tab")
        app.textFields["address"].typeText(site.address + "/two\n")
        until("the private page didn’t open", 20) { self.words["The second page"].exists }
        check(currentSpace == "Private", "not in the private space: \(currentSpace)")
    }

    /// Through the share sheet of another app's kind: Valerie's own has every app's share extensions too.
    func testShareSheet() async throws {
        try await begin()
        share("Read Later")
        until("nothing was saved", 10) { self.app.staticTexts["Saved to your reading list"].exists }
        link("valerie://reading-list")
        // The bar has the address too, so only the list's own row counts.
        wait(app.buttons["reading-item"].firstMatch)
        shot("shared-reading-list")
        app.buttons["Done"].firstMatch.tap()
        settle()

        openTabs()
        let before = rows
        app.buttons["close-tabs"].tap()
        settle()
        share("Open in Valerie")
        settle(3)
        openTabs()
        until("no new tab: \(before) before") { self.rows == before + 1 }
        shot("shared-open")
    }

    private var rows: Int { app.collectionViews.buttons.matching(NSPredicate(format: "label CONTAINS 'First' AND NOT identifier IN {'close-tab', 'swipe-close', 'swipe-keep'}")).count }

    private func share(_ choice: String) {
        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1' OR label CONTAINS 'First'")).firstMatch.press(forDuration: 1)
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Share'")).firstMatch
        wait(item)
        item.tap()
        let valerie = app.cells.matching(NSPredicate(format: "label == 'Valerie'")).firstMatch
        wait(valerie, 30)
        shot("share-sheet")
        valerie.tap()
        let button = app.buttons[choice]
        wait(button, 30)
        settle()
        shot("share-card")
        button.tap()
    }
}
import XCTest

/// Links and pages that come from outside the app.
@MainActor final class OutsideTests: Walk {
    private var site: Site!
    private var words: XCUIElementQuery { app.webViews.staticTexts }
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    private func begin() async throws {
        site = try await Site(main: "<meta name=viewport content='width=device-width'><title>First</title><body style='font:24px system-ui;padding:80px 24px'><p>The first page</p>")
        try launch("outside", synced: false, open: [site.address + "/"])
        until("the page didn’t open", 40) { self.words["The first page"].exists }
    }

    private func link(_ address: String) {
        XCUIDevice.shared.system.open(URL(string: address)!)
        let ask = springboard.buttons["Open"]
        if ask.waitForExistence(timeout: 2) { ask.tap() }
        settle(1)
        check(app.wait(for: .runningForeground, timeout: 10), "Valerie isn’t in front after \(address)")
    }

    func testLinksOpenTheRightScreen() async throws {
        try await begin()
        link("valerie://open?url=" + site.address.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! + "%2Ftwo")
        until("the link’s page didn’t open", 20) { self.words["The second page"].exists }

        // None of these may change anything.
        let tabs = app.buttons["tabs"].label
        let alerts = app.alerts.count
        if alerts > 0 { print("ALERT before any bad link:", app.alerts.firstMatch.debugDescription) }
        for bad in ["valerie://open?url=javascript%3Aalert(1)", "valerie://open?url=file%3A%2F%2F%2Fetc%2Fpasswd", "valerie://settings", "valerie://search?q=x", "valerie://run?cmd=close_tab"] {
            link(bad)
            until("the page went away after \(bad)") { self.words["The second page"].exists }
            check(app.alerts.count == alerts, "\(app.alerts.count) messages after \(bad), \(alerts) before: \(app.alerts.firstMatch.debugDescription)")
            check(!app.textFields["address"].exists, "the search field after \(bad)")
            check(!app.navigationBars.firstMatch.exists, "a sheet after \(bad)")
            check(app.buttons["tabs"].label == tabs, "\(app.buttons["tabs"].label) after \(bad), not \(tabs)")
        }

        link("valerie://search")
        wait(app.textFields["address"])
        shot("link-search")

        link("valerie://reading-list")
        wait(app.navigationBars["Reading List"])
        check(!app.textFields["address"].exists, "the search field stayed over the reading list")

        link("valerie://new-tab")
        until("the start page didn’t come") { !self.words["The second page"].exists && !self.app.navigationBars.firstMatch.exists }
        check(currentSpace == "Personal", "another space: \(currentSpace)")
        shot("link-new-tab")

        link("valerie://private-tab")
        wait(app.textFields["address"])
        shot("link-private-tab")
        app.textFields["address"].typeText(site.address + "/two\n")
        until("the private page didn’t open", 20) { self.words["The second page"].exists }
        check(currentSpace == "Private", "not in the private space: \(currentSpace)")
    }

    /// Through the share sheet of another app's kind: Valerie's own has every app's share extensions too.
    func testShareSheet() async throws {
        try await begin()
        share("Read Later")
        until("nothing was saved", 10) { self.app.staticTexts["Saved to your reading list"].exists }
        link("valerie://reading-list")
        // The bar has the address too, so only the list's own row counts.
        wait(app.buttons["reading-item"].firstMatch)
        shot("shared-reading-list")
        app.buttons["Done"].firstMatch.tap()
        settle()

        openTabs()
        let before = rows
        app.buttons["close-tabs"].tap()
        settle()
        share("Open in Valerie")
        settle(3)
        openTabs()
        until("no new tab: \(before) before") { self.rows == before + 1 }
        shot("shared-open")
    }

    private var rows: Int { app.collectionViews.buttons.matching(NSPredicate(format: "label CONTAINS 'First' AND NOT identifier IN {'close-tab', 'swipe-close', 'swipe-keep'}")).count }

    private func share(_ choice: String) {
        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1' OR label CONTAINS 'First'")).firstMatch.press(forDuration: 1)
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Share'")).firstMatch
        wait(item)
        item.tap()
        let valerie = app.cells.matching(NSPredicate(format: "label == 'Valerie'")).firstMatch
        wait(valerie, 30)
        shot("share-sheet")
        valerie.tap()
        let button = app.buttons[choice]
        wait(button, 30)
        settle()
        shot("share-card")
        button.tap()
    }
}
