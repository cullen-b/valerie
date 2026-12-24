import XCTest

/// After an update, What's New waits among the tabs; its card leads to the choices about usage numbers, and goes.
@MainActor final class WhatsNewTests: Walk {
    func testWaitsInTheBackgroundAndAsksOnce() throws {
        // Nobody is there, so nothing counts a test.
        more = ["VALERIE_USAGE_COUNTER": "https://127.0.0.1:9/", "VALERIE_WHATS_NEW": "1"]
        try launch("whats-new", synced: false, settings: "mobile: { tour: false }")
        // The tab's own row has the same name and may be off the screen.
        let named = app.buttons.matching(identifier: "What’s New")
        var show: XCUIElement?
        until("nothing told of the news", 40) { show = named.allElementsBoundByIndex.first { $0.isHittable }; return show != nil }
        check(!app.webViews.staticTexts["What’s New"].exists, "it opened in front")
        shot("whats-new-told")
        show?.tap()
        let choices = app.webViews.buttons["See the choices"].firstMatch
        wait(choices, 20)
        settle()
        shot("whats-new-page")
        choices.tap()
        wait(app.buttons["usage-nothing"])
        check(app.buttons["usage-nothing"].isSelected, "it isn’t off")
        shot("whats-new-choices")
        app.navigationBars.buttons["Done"].tap()
        until("the card stayed") { !choices.exists }
        settle()
        shot("whats-new-answered")
    }
}
