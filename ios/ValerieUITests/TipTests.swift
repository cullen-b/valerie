import StoreKitTest
import XCTest

/// "Support Valerie", with a pretend App Store that sells what Tips.storekit says.
@MainActor final class TipTests: Walk {
    private func store() throws -> SKTestSession {
        let s = try SKTestSession(configurationFileNamed: "Tips")
        s.resetToDefaultState()
        s.clearTransactions()
        s.disableDialogs = true
        return s
    }

    private func find(_ e: XCUIElement) {
        let screen = app.windows.firstMatch
        for _ in 0..<8 where !(e.exists && e.isHittable) { screen.at(0.5, 0.8).press(forDuration: 0.05, thenDragTo: screen.at(0.5, 0.4)); settle(0.6) }
        wait(e)
    }

    func testGivingSomething() throws {
        let s = try store()
        try launch("tips", synced: false)
        openAllSettings()
        find(app.buttons["tips"])
        settle()
        shot("tips-row")
        app.buttons["tips"].tap()
        wait(app.buttons["tip-small"])
        settle()
        shot("tips-top")
        check(app.buttons["tip-large"].label.contains("25"), "the prices aren’t the store’s")
        find(app.buttons["tip-own"])
        check(app.buttons["tip-own"].label.contains("3"), "your own amount doesn’t start at 3")
        app.buttons["More"].tap()
        until("More does nothing") { self.app.buttons["tip-own"].label.contains("4") }
        find(app.buttons["tip-yearly"])
        settle()
        shot("tips-bottom")
        app.buttons["tip-own"].tap()
        until("nothing was bought", 20) { !s.allTransactions().isEmpty }
        XCTAssertEqual(s.allTransactions().first?.productIdentifier, "dev.valerie.browser.tip.small")
        until("no thank-you", 15) { self.app.staticTexts["tips-title"].label == "Thank you!" }
        for _ in 0..<3 { app.swipeDown() }
        settle()
        shot("tips-thanks")
        find(app.buttons["tip-yearly"])
        app.buttons["tip-yearly"].tap()
        until("the subscription isn’t on", 20) { self.app.buttons["tip-yearly"].label.contains("Active") }
        settle()
        shot("tips-supporter")
    }
}
