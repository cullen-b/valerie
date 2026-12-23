import XCTest

/// Filtering a page's list and comparing tabs. There's no model in a simulator, so a stand-in goes by an item's words (VALERIE_MODEL).
@MainActor final class OnDeviceTests: Walk {
    private var site: Site!
    private let phone = "<meta name=viewport content='width=device-width'>"
    private var words: XCUIElementQuery { app.webViews.staticTexts }

    private func begin(model: String = "ready", open: [String] = ["/", "/a", "/b"], settings: String? = nil) async throws {
        let rows = ["Senate votes on politics", "A new telescope sees far", "City politics heats up", "Bread that needs no oven", "The politics of tea", "Rivers of the north", "Old maps found in attic", "How whales sleep"]
        let list = rows.enumerated().map { "<li class=story style='padding:14px 0'><a href='/s\($0)'>\($1)</a></li>" }.joined()
        func shop(_ name: String, _ price: String, _ more: String) -> String { phone + "<title>\(name)</title><body style='font:20px system-ui'><h1>\(name)</h1><p>Price: \(price)</p><p>\(more)</p><p>A tent for two people that packs small.</p>" }
        site = try await Site(main: phone + "<title>News</title><body style='font:20px system-ui'><h1>News today</h1><ul>\(list)</ul>",
                              more: ["/a": shop("Tent One", "$120", "Weight: 3 lb"), "/b": shop("Tent Two", "$340", "Nothing else here")])
        more["VALERIE_MODEL"] = model
        try launch("model", synced: false, open: open.map { site.address + $0 }, settings: settings)
        until("the page didn’t open", 40) { self.words["News today"].exists }
        settle(1.5)
    }

    private func askAddress() {
        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1'")).firstMatch.tap()
        wait(app.textFields["address"])
        settle()
    }

    func testFilterHidesAndGivesBack() async throws {
        try await begin()
        askAddress()
        shot("model-offers")
        app.buttons["Filter This Page"].tap()
        wait(app.textFields["filter-text"])
        wait(app.buttons["Hide politics"])
        settle()
        shot("filter-sheet")
        app.buttons["Hide politics"].tap()
        wait(app.buttons["filter-pill"])
        until("the pill doesn’t count three", 10) { self.app.buttons["filter-pill"].label.contains("3 hidden") }
        check(!words["The politics of tea"].exists && words["How whales sleep"].exists, "the wrong items went")
        settle()
        shot("filter-on")
        app.buttons["Show"].tap()
        until("hidden items didn’t come back") { self.words["The politics of tea"].exists }
        app.buttons["Hide"].tap()
        until("they didn’t go again") { !self.words["The politics of tea"].exists }
        // Loaded again, the page keeps its filter.
        site.forget()
        app.buttons.matching(NSPredicate(format: "label == 'Reload'")).allElementsBoundByIndex.first { $0.isHittable }?.tap()
        until("it wasn’t loaded again", 10) { self.site.asked.contains { $0.path == "/" } }
        until("the filter forgot the page", 15) { !self.words["The politics of tea"].exists && self.app.buttons["filter-pill"].label.contains("3 hidden") }
        app.buttons["filter-end"].tap()
        until("ending it left things hidden") { self.words["The politics of tea"].exists && !self.app.buttons["filter-pill"].exists }
        // Typed in the search field it starts at once.
        askAddress()
        app.textFields["address"].typeText("filter only about whales")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'filter only about whales' AND label CONTAINS 'Filter This Page'")).firstMatch.tap()
        until("typing it didn’t filter", 10) { self.app.buttons["filter-pill"].exists && self.app.buttons["filter-pill"].label.contains("7 hidden") }
        words["How whales sleep"].tap()
        until("another page kept the filter", 10) { !self.app.buttons["filter-pill"].exists }
    }

    func testCompareTabs() async throws {
        try await begin()
        askAddress()
        app.buttons["Compare Tabs"].tap()
        let rows = app.buttons.matching(identifier: "compare-tab")
        wait(rows.firstMatch)
        for name in ["Tent One", "Tent Two"] {
            let row = rows.matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", name, name == "Tent One" ? "/a" : "/b")).firstMatch
            (row.exists ? row : rows.element(boundBy: name == "Tent One" ? 1 : 2)).tap()
        }
        rows.element(boundBy: 0).tap()
        shot("compare-pick")
        app.buttons["compare-go"].tap()
        let facts = app.buttons.matching(identifier: "fact")
        until("the prices aren’t there", 30) { facts.matching(NSPredicate(format: "label CONTAINS '$120' OR label CONTAINS '$340'")).count == 2 }
        until("it never finished", 30) { self.app.buttons["Copy as a Table"].exists || !self.app.activityIndicators.firstMatch.exists }
        check(facts.matching(NSPredicate(format: "label CONTAINS 'Not on the page'")).firstMatch.exists, "a missing weight isn’t called missing")
        check(!app.staticTexts["Rating"].exists, "a fact that no page has takes up room")
        settle()
        shot("compare-done")
        facts.matching(NSPredicate(format: "label CONTAINS '$340'")).firstMatch.tap()
        until("the fact didn’t lead to its page", 15) { self.words.matching(NSPredicate(format: "label CONTAINS 'Price: $340'")).firstMatch.exists }
    }

    /// The way to Apple's model itself: the framework that nothing links, and the model that a simulator borrows from its Mac if that has one.
    func testTheRealModel() async throws {
        try await begin(model: "real")
        askAddress()
        app.buttons["Filter This Page"].tap()
        let idea = app.buttons["Hide politics"], note = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Apple’s model' OR label CONTAINS 'Apple Intelligence'")).firstMatch
        until("the sheet never said whether there’s a model", 60) { idea.exists || note.exists }
        guard idea.exists else { throw XCTSkip("no model here: \(note.label)") }
        idea.tap()
        until("the model hid nothing", 90) { self.app.buttons["filter-pill"].exists && !self.words["Senate votes on politics"].exists }
        check(words["How whales sleep"].exists, "it hid the whales too")
        shot("filter-real")
    }

    func testNoOffersWithoutTheModel() async throws {
        try await begin(model: "never")
        askAddress()
        app.buttons["Filter This Page"].tap()
        wait(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'doesn’t have Apple’s model'")).firstMatch)
        app.buttons["Cancel"].tap()
        settle()
        askAddress()
        check(!app.buttons["Filter This Page"].exists && app.buttons["Copy Link"].exists, "it’s still offered where there’s no model")
        app.terminate()
        try await begin(settings: "mobile: {on_device_ai: {enabled: false}}")
        askAddress()
        check(!app.buttons["Filter This Page"].exists && app.buttons["Copy Link"].exists, "it’s offered though the settings say no")
    }
}
