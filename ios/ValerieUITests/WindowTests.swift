import XCTest

/// An iPad's windows with one page each.
@MainActor final class WindowTests: Walk {
    func testPageGetsItsOwnWindowAndComesBack() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "only an iPad has windows")
        let site = try await Site(main: "<meta name=viewport content='width=device-width'><title>Desk</title><body><h1>On the desk</h1>")
        try launch("window", synced: false, open: [site.address + "/"])
        until("the page didn’t open", 40) { self.app.webViews.staticTexts["On the desk"].exists }
        let address = app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1'")).firstMatch
        address.press(forDuration: 1)
        let open = app.buttons["Open in New Window"]
        wait(open)
        open.tap()
        let field = app.textFields["window-address"]
        wait(field)
        until("the window has no page", 30) { self.app.webViews.staticTexts["On the desk"].exists }
        settle(1.5)
        shot("page-window")
        app.buttons["Move to Your Tabs"].tap()
        until("the window stayed", 12) { !field.exists }
        until("your tabs aren’t in front") { address.exists && address.isHittable && self.app.webViews.staticTexts["On the desk"].exists }
        settle(1)
        shot("back-in-tabs")
    }
}
import XCTest

/// An iPad's windows with one page each.
@MainActor final class WindowTests: Walk {
    func testPageGetsItsOwnWindowAndComesBack() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "only an iPad has windows")
        let site = try await Site(main: "<meta name=viewport content='width=device-width'><title>Desk</title><body><h1>On the desk</h1>")
        try launch("window", synced: false, open: [site.address + "/"])
        until("the page didn’t open", 40) { self.app.webViews.staticTexts["On the desk"].exists }
        let address = app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1'")).firstMatch
        address.press(forDuration: 1)
        let open = app.buttons["Open in New Window"]
        wait(open)
        open.tap()
        let field = app.textFields["window-address"]
        wait(field)
        until("the window has no page", 30) { self.app.webViews.staticTexts["On the desk"].exists }
        settle(1.5)
        shot("page-window")
        app.buttons["Move to Your Tabs"].tap()
        until("the window stayed", 12) { !field.exists }
        until("your tabs aren’t in front") { address.exists && address.isHittable && self.app.webViews.staticTexts["On the desk"].exists }
        settle(1)
        shot("back-in-tabs")
    }
}
