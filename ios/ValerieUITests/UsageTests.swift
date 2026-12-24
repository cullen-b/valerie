import XCTest

/// The last question of the setup: off unless you opt in, with the exact messages behind the info buttons.
@MainActor final class UsageTests: Walk {
    private func choice(_ share: String) -> XCUIElement { app.buttons["usage-" + share] }

    func testAskedLastAndOffUnlessYouOptIn() throws {
        // Nobody is there, so nothing counts a test.
        more = ["VALERIE_USAGE_COUNTER": "https://127.0.0.1:9/"]
        try launch("usage", welcomed: false, synced: false, settings: "mobile: { tour: false, ask_notifications: false }")
        wait(app.buttons["Start Without Sync"], 40)
        startWithoutSync()
        wait(choice("nothing"))
        settle()
        shot("usage-ask")
        check(choice("nothing").isSelected && !choice("with_id").isSelected && !choice("without_id").isSelected, "it isn’t off to begin with")
        app.buttons["usage-info-with_id"].tap()
        wait(app.staticTexts["usage-message"])
        settle()
        shot("usage-info")
        check(app.staticTexts["usage-message"].label.contains(#"{"app":"ios","days":3,"id":""#), "the message isn’t there word for word")
        app.navigationBars.buttons["Done"].tap()
        settle()
        choice("without_id").tap()
        until("the choice didn’t take") { self.choice("without_id").isSelected && !self.choice("nothing").isSelected }
        for _ in 0..<4 where !app.buttons["Finish Setup"].isHittable { app.swipeUp(); settle() }
        app.buttons["Finish Setup"].tap()
        openAllSettings()
        let row = app.buttons["Usage Numbers"]
        for _ in 0..<5 where !(row.exists && row.isHittable) { app.swipeUp(); settle() }
        row.tap()
        wait(choice("without_id"))
        settle()
        shot("usage-settings")
        check(choice("without_id").isSelected, "Settings forgot the choice")
    }
}
