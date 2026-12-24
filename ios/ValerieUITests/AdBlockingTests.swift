import XCTest

/// Ad blocking with lists that the test's own site serves: from the settings and added on the phone, off for a site and back on, and past
/// a page that a filter blocks.
@MainActor final class AdBlockingTests: Walk {
    private var site: Site!
    private let phone = "<meta name=viewport content='width=device-width'>"
    private var words: XCUIElementQuery { app.webViews.staticTexts }

    private func begin(_ settings: (String) -> String) async throws {
        let ads = phone + """
        <title>Paper</title><body style='font:24px system-ui;padding:40px 24px'><p>The news</p><p class=their-ad>Their ad</p><p class=added-ad>Added ad</p>
        <p id=mine>My rule</p><img src='/pixel-ad/1' width=1 height=1>
        """
        site = try await Site(main: phone + "<title>Start</title><p>The start</p>", more: [
            "/paper": ads, "/list.txt": "[Adblock Plus 2.0]\n! Title: The paper’s list\n##.their-ad\n/pixel-ad/*\n", "/more.txt": "! Title: Added here\n##.added-ad\n",
        ])
        try launch("ads", synced: false, open: [site.address + "/"], settings: settings(site.address))
        until("the page didn’t open", 60) { self.words["The start"].exists }
    }

    private func tools() {
        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1'")).firstMatch.tap()
        wait(app.textFields["address"])
        app.buttons["Tools"].tap()
        wait(app.navigationBars["Page Tools"])
        settle(1)
    }

    private func open(_ path: String) {
        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1'")).firstMatch.tap()
        wait(app.textFields["address"])
        app.textFields["address"].typeText(site.address + path + "\n")
    }

    private func switchBlocking() {
        tools()
        pageSwitch(app.switches["Block Ads and Trackers"])
        app.switches["Block Ads and Trackers"].switches.firstMatch.tap()
        let done = app.buttons["Done"].firstMatch
        if done.exists { done.tap() }
        settle(2)
    }

    private func gone(_ word: String) -> Bool { !words[word].exists }

    func testListsHideAndTheSwitchBringsBack() async throws {
        try await begin { "content_blocking: {lists: [\"\($0)/list.txt\"]}\nrules: [{hide: \"#mine\"}]" }
        openAllSettings()
        let row = app.buttons["Ad Blocking"]
        for _ in 0..<5 where !(row.exists && row.isHittable) { app.windows.firstMatch.at(0.5, 0.8).press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.at(0.5, 0.4)); settle() }
        row.tap()
        wait(app.navigationBars["Ad Blocking"])
        until("the list from the settings didn’t come", 60) { self.app.staticTexts["The paper’s list"].exists }
        let field = app.textFields["list-address"]
        field.tap()
        field.typeText("nonsense\n")
        wait(app.staticTexts["That isn’t a web address."])
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + site.address + "/more.txt\n")
        until("the added list didn’t come", 60) { self.app.staticTexts["Added here"].exists }
        until("it never got done", 90) { self.app.buttons["refresh-lists"].label.contains("Refresh Now") }
        shot("ad-blocking")
        site.forget()
        app.buttons["refresh-lists"].tap()
        until("Refresh Now didn’t ask for the lists") { Set(self.site.asked.map(\.path)).isSuperset(of: ["/list.txt", "/more.txt"]) }
        until("it never got done", 90) { self.app.buttons["refresh-lists"].label.contains("Refresh Now") }
        app.navigationBars.buttons.firstMatch.tap()
        wait(app.buttons["Done"].firstMatch)
        app.buttons["Done"].firstMatch.tap()
        settle()
        if sheetOpen { app.buttons["close-tabs"].tap(); settle() }

        open("/paper")
        until("the page didn’t open", 20) { self.words["The news"].exists }
        settle(1)
        check(gone("Their ad") && gone("Added ad") && gone("My rule"), "an ad shows")
        check(!site.asked.contains { $0.path == "/pixel-ad/1" }, "the ad’s request went out")
        shot("ads-hidden")
        switchBlocking()
        until("the switch didn’t bring the ads back", 20) { !self.gone("Their ad") && !self.gone("Added ad") }
        check(gone("My rule"), "a rule of your own depends on ad blocking")
        check(site.asked.contains { $0.path == "/pixel-ad/1" }, "the request is still blocked")
        shot("ads-back")
        switchBlocking()
        until("the ads stayed", 20) { !self.gone("The news") && self.gone("Their ad") && self.gone("Added ad") }
    }

    func testOpenAnyway() async throws {
        try await begin { _ in "content_blocking: {lists: []}\nrules: [{block: \"/paper$document\"}]" }
        // The rules come a moment after the app.
        for _ in 0..<10 where !app.buttons["Open Anyway"].exists {
            open("/paper")
            settle(3)
        }
        wait(app.staticTexts["127.0.0.1 is blocked"])
        shot("blocked")
        app.buttons["Open Anyway"].tap()
        until("the page stayed blocked", 20) { self.words["The news"].exists }
    }
}
import XCTest

/// Ad blocking with lists that the test's own site serves: from the settings and added on the phone, off for a site and back on, and past
/// a page that a filter blocks.
@MainActor final class AdBlockingTests: Walk {
    private var site: Site!
    private let phone = "<meta name=viewport content='width=device-width'>"
    private var words: XCUIElementQuery { app.webViews.staticTexts }

    private func begin(_ settings: (String) -> String) async throws {
        let ads = phone + """
        <title>Paper</title><body style='font:24px system-ui;padding:40px 24px'><p>The news</p><p class=their-ad>Their ad</p><p class=added-ad>Added ad</p>
        <p id=mine>My rule</p><img src='/pixel-ad/1' width=1 height=1>
        """
        site = try await Site(main: phone + "<title>Start</title><p>The start</p>", more: [
            "/paper": ads, "/list.txt": "[Adblock Plus 2.0]\n! Title: The paper’s list\n##.their-ad\n/pixel-ad/*\n", "/more.txt": "! Title: Added here\n##.added-ad\n",
        ])
        try launch("ads", synced: false, open: [site.address + "/"], settings: settings(site.address))
        until("the page didn’t open", 60) { self.words["The start"].exists }
    }

    private func tools() {
        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1'")).firstMatch.tap()
        wait(app.textFields["address"])
        app.buttons["Tools"].tap()
        wait(app.navigationBars["Page Tools"])
        settle(1)
    }

    private func open(_ path: String) {
        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1'")).firstMatch.tap()
        wait(app.textFields["address"])
        app.textFields["address"].typeText(site.address + path + "\n")
    }

    private func switchBlocking() {
        tools()
        app.switches["Block Ads and Trackers"].switches.firstMatch.tap()
        let done = app.buttons["Done"].firstMatch
        if done.exists { done.tap() }
        settle(2)
    }

    private func gone(_ word: String) -> Bool { !words[word].exists }

    func testListsHideAndTheSwitchBringsBack() async throws {
        try await begin { "content_blocking: {lists: [\"\($0)/list.txt\"]}\nrules: [{hide: \"#mine\"}]" }
        openTabs()
        // The system's menus have a Settings of their own, which is nowhere on the screen.
        let screen = app.windows.firstMatch.frame
        app.buttons.matching(identifier: "Settings").allElementsBoundByIndex.last { $0.frame.width > 1 && screen.contains($0.frame) }?.tap()
        wait(app.navigationBars["Settings"])
        settle()
        let row = app.buttons["Ad Blocking"]
        for _ in 0..<5 where !(row.exists && row.isHittable) { app.windows.firstMatch.at(0.5, 0.8).press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.at(0.5, 0.4)); settle() }
        row.tap()
        wait(app.navigationBars["Ad Blocking"])
        until("the list from the settings didn’t come", 60) { self.app.staticTexts["The paper’s list"].exists }
        let field = app.textFields["list-address"]
        field.tap()
        field.typeText("nonsense\n")
        wait(app.staticTexts["That isn’t a web address."])
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + site.address + "/more.txt\n")
        until("the added list didn’t come", 60) { self.app.staticTexts["Added here"].exists }
        until("it never got done", 90) { self.app.buttons["refresh-lists"].label.contains("Refresh Now") }
        shot("ad-blocking")
        site.forget()
        app.buttons["refresh-lists"].tap()
        until("Refresh Now didn’t ask for the lists") { Set(self.site.asked.map(\.path)).isSuperset(of: ["/list.txt", "/more.txt"]) }
        until("it never got done", 90) { self.app.buttons["refresh-lists"].label.contains("Refresh Now") }
        app.navigationBars.buttons.firstMatch.tap()
        wait(app.buttons["Done"].firstMatch)
        app.buttons["Done"].firstMatch.tap()
        settle()
        if sheetOpen { app.buttons["close-tabs"].tap(); settle() }

        open("/paper")
        until("the page didn’t open", 20) { self.words["The news"].exists }
        settle(1)
        check(gone("Their ad") && gone("Added ad") && gone("My rule"), "an ad shows")
        check(!site.asked.contains { $0.path == "/pixel-ad/1" }, "the ad’s request went out")
        shot("ads-hidden")
        switchBlocking()
        until("the switch didn’t bring the ads back", 20) { !self.gone("Their ad") && !self.gone("Added ad") }
        check(gone("My rule"), "a rule of your own depends on ad blocking")
        check(site.asked.contains { $0.path == "/pixel-ad/1" }, "the request is still blocked")
        shot("ads-back")
        switchBlocking()
        until("the ads stayed", 20) { !self.gone("The news") && self.gone("Their ad") && self.gone("Added ad") }
    }

    func testOpenAnyway() async throws {
        try await begin { _ in "content_blocking: {lists: []}\nrules: [{block: \"/paper$document\"}]" }
        // The rules come a moment after the app.
        for _ in 0..<10 where !app.buttons["Open Anyway"].exists {
            open("/paper")
            settle(3)
        }
        wait(app.staticTexts["127.0.0.1 is blocked"])
        shot("blocked")
        app.buttons["Open Anyway"].tap()
        until("the page stayed blocked", 20) { self.words["The news"].exists }
    }
}
