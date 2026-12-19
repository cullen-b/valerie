import XCTest

/// Walks through the app the way a person would, on real pages, and keeps a screenshot of each stop.
///
///     TEST_RUNNER_SHOTS=<folder> TEST_RUNNER_SYNC=<demo sync folder> xcodebuild test -only-testing:ValerieUITests/TourTests …
///
/// Without SYNC, the tests that need another device's tabs are skipped.
@MainActor final class TourTests: XCTestCase {
    private var app: XCUIApplication!
    private let env = ProcessInfo.processInfo.environment

    override func setUp() async throws { continueAfterFailure = false }

    private func launch(_ profile: String, fresh: Bool = true, welcomed: Bool = true, synced: Bool = true, arguments: [String] = []) throws {
        app = XCUIApplication()
        app.launchEnvironment["VALERIE_PROFILE"] = profile
        if fresh { app.launchEnvironment["VALERIE_FRESH"] = "1" }
        if welcomed { app.launchEnvironment["VALERIE_WELCOMED"] = "1" }
        if synced {
            guard let folder = env["SYNC"] else { throw XCTSkip("no demo sync folder") }
            app.launchEnvironment["VALERIE_SYNC_FOLDER"] = folder
        }
        app.launchArguments = arguments
        app.launch()
    }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if let folder = env["SHOTS"] { try? s.pngRepresentation.write(to: URL(filePath: folder).appending(path: (env["DEVICE"].map { $0 + "-" } ?? "") + name + ".png")) }
    }

    private func wait(_ e: XCUIElement, _ seconds: Double = 20, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(e.waitForExistence(timeout: seconds), "\(e) never showed up", file: file, line: line)
    }

    private var wide: Bool { app.buttons["Hide sidebar"].exists }
    private var bar: XCUIElement { app.otherElements["bar"] }

    private func openTabs() {
        if wide { return }
        wait(app.buttons["tabs"])
        app.buttons["tabs"].tap()
        wait(app.buttons["New tab"])
    }

    private func go(_ text: String) {
        let field = app.textFields["address"]
        wait(field)
        field.typeText(text + "\n")
    }

    private func settle(_ seconds: Double = 1.2) { Thread.sleep(forTimeInterval: seconds) }

    func testWelcome() throws {
        try launch("welcome", welcomed: false, synced: false)
        wait(app.buttons["Sync With My Computer"])
        settle()
        shot("welcome")
        app.buttons["Sync With My Computer"].tap()
        wait(app.secureTextFields["GitHub token"])
        settle(0.6)
        shot("welcome-sync")
        app.buttons["Not now"].tap()
        wait(app.buttons["Search or go to a site"].firstMatch)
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
        if !wide {
            app.buttons["tabs"].tap()
            wait(app.buttons["Kyoto"])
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
        if !wide { app.buttons["Close"].firstMatch.tap() }
        settle(3)
        shot("mobile")
        guard !wide, bar.exists else { return }
        bar.swipeRight()
        settle(0.8)
        shot("swiped")
    }

    func testRightToLeft() throws {
        try launch("rtl", arguments: ["-AppleLanguages", "(ar)", "-AppleLocale", "ar_SA", "-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES"])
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
