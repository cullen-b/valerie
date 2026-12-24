import XCTest

/// Walks through the app the way a person would, on real pages, and keeps a screenshot of each stop.
@MainActor final class TourTests: Walk {
    func testWelcome() throws {
        try launch("welcome", welcomed: false, synced: false)
        wait(app.buttons["clean-up"], 40)
        settle()
        shot("welcome")
        setUp(until: app.buttons["Sync Through GitHub"])
        settle()
        shot("welcome-choose-sync")
        app.buttons["Sync Through GitHub"].tap()
        wait(app.buttons["Sign In With GitHub"])
        settle(0.6)
        shot("welcome-sync")
        startWithoutSync()
        wait(app.buttons["Skip"])
        app.buttons["Skip"].tap()
        wait(app.textFields["address"])
        settle()
        shot("start")
    }

    func testBrowse() throws {
        try launch("browse")
        openTabs()
        wait(app.buttons["Wikipedia"])
        settle(2.5)
        shot("tabs")
        app.buttons["Wikipedia"].tap()
        wait(app.webViews.firstMatch)
        wait(app.webViews.links.firstMatch, 40)
        settle(2)
        shot("page")
        let web = app.webViews.firstMatch
        web.swipeUp(velocity: .slow)
        web.swipeUp()
        settle()
        shot("scrolled")
        web.swipeDown()
        settle(0.6)
        if !sidebarShown {
            openTabs()
            app.buttons["Trips"].tap()
            wait(app.buttons["Kyoto"])
            settle(0.5)
            app.buttons["Kyoto"].tap()
            settle(5)
            shot("second-page")
        }
    }

    func testCommandBar() throws {
        try launch("command")
        let search = app.buttons["Search or go to a site"].firstMatch
        wait(search)
        settle(2)
        search.tap()
        wait(app.textFields["address"])
        settle()
        shot("command-empty")
        app.textFields["address"].typeText("swift")
        settle(1.8)
        shot("command-typed")
        app.textFields["address"].typeText(".org\n")
        wait(app.webViews.links.firstMatch, 40)
        settle(2)
        shot("typed-address")
    }

    func testSpaces() throws {
        try launch("spaces")
        openTabs()
        wait(app.buttons["Work"])
        settle()
        app.buttons["Work"].firstMatch.tap()
        settle()
        shot("tabs-light")
        app.buttons["Mobile"].firstMatch.tap()
        settle(0.8)
        if sheetOpen { app.buttons["close-tabs"].firstMatch.tap() }
        settle(3)
        shot("mobile")
        guard bar.exists else { return }
        bar.swipeRight()
        settle(0.8)
        shot("swiped")
    }

    func testRightToLeft() throws {
        try launch("rtl", arguments: ["-AppleLanguages", "(ar)", "-AppleLocale", "ar_SA", "-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES"])
        wait(app.buttons["Wikipedia"].exists ? app.buttons["Wikipedia"] : app.buttons["tabs"])
        settle(2)
        shot("rtl-start")
        openTabs()
        settle(2)
        shot("rtl")
    }

    func testBigText() throws {
        try launch("big", arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        openTabs()
        settle(2)
        shot("big-text")
    }

    /// Switches between tabs and spaces; the app writes how long each switch took to its log, under "speed".
    func testSpeed() throws {
        try launch("speed", open: ["https://en.wikipedia.org/wiki/Lisbon", "https://en.wikipedia.org/wiki/Kyoto", "https://en.wikipedia.org/wiki/Swift_(programming_language)"])
        for name in ["Kyoto", "Swift", "Lisbon", "Kyoto", "Swift", "Lisbon", "Kyoto", "Lisbon"] {
            openTabs()
            app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'en.wikipedia.org' OR label CONTAINS[c] %@", name)).allElementsBoundByIndex.last?.tap()
            settle(2)
        }
        for space in ["Work", "Personal", "Work", "Personal"] {
            openTabs()
            app.buttons[space].firstMatch.tap()
            settle(0.8)
        }
    }

    /// A phone on its side, and back.
    func testLandscape() throws {
        try launch("side", open: ["https://en.wikipedia.org/wiki/Lisbon"])
        wait(app.webViews.links.firstMatch, 40)
        settle(2)
        XCUIDevice.shared.orientation = .landscapeLeft
        settle(2)
        shot("landscape")
        openTabs()
        settle()
        shot("landscape-tabs")
        XCUIDevice.shared.orientation = .portrait
        settle()
    }

    /// A closed app comes back on the page it was on, showing its picture before anything loads.
    func testComesBack() throws {
        try launch("back")
        let search = app.buttons["Search or go to a site"].firstMatch
        wait(search)
        search.tap()
        go("en.wikipedia.org/wiki/Lisbon")
        wait(app.webViews.links.firstMatch, 40)
        settle(3)
        XCUIDevice.shared.press(.home)
        settle(3)
        app.terminate()
        try launch("back", fresh: false)
        shot("relaunch")
        wait(app.webViews.links.firstMatch, 40)
    }
}
