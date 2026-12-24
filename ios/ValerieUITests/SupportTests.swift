import XCTest

/// The line at the bottom of Settings: another message each time, and a link that opens in Valerie.
@MainActor final class SupportTests: Walk {
    func testAnotherMessageEachTime() throws {
        try launch("support", synced: false)
        let first = message()
        shot("support-line")
        app.navigationBars["Settings"].buttons["Done"].tap()
        settle()
        let second = message()
        check(first != second, "the same message twice: \(first)")
        link.tap()
        until("Settings stays open") { !self.app.navigationBars["Settings"].exists }
    }

    private var link: XCUIElement { app.descendants(matching: .any)["support-link"].firstMatch }

    private func message() -> String {
        openAllSettings()
        let screen = app.windows.firstMatch
        for _ in 0..<7 where !(link.exists && link.isHittable) { screen.at(0.5, 0.8).press(forDuration: 0.05, thenDragTo: screen.at(0.5, 0.3)); settle() }
        wait(link)
        return app.staticTexts.matching(NSPredicate(format: "label CONTAINS '$5'")).firstMatch.label
    }
}
