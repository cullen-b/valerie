import XCTest

/// What every walk through the app needs: launching it with its own data, finding things, and keeping screenshots.
///
///     TEST_RUNNER_SHOTS=<folder> TEST_RUNNER_SYNC=<demo sync folder> xcodebuild test …
///
/// Without SYNC, the tests that need another device's tabs are skipped.
@MainActor class Walk: XCTestCase {
    var app: XCUIApplication!
    let env = ProcessInfo.processInfo.environment

    override func setUp() async throws { continueAfterFailure = false }

    func launch(_ profile: String, fresh: Bool = true, welcomed: Bool = true, synced: Bool = true, open: [String] = [], arguments: [String] = []) throws {
        app = XCUIApplication()
        app.launchEnvironment["VALERIE_PROFILE"] = profile
        if fresh { app.launchEnvironment["VALERIE_FRESH"] = "1" }
        if welcomed { app.launchEnvironment["VALERIE_WELCOMED"] = "1" }
        if !open.isEmpty { app.launchEnvironment["VALERIE_OPEN"] = open.joined(separator: " ") }
        if synced {
            guard let folder = env["SYNC"] else { throw XCTSkip("no demo sync folder") }
            app.launchEnvironment["VALERIE_SYNC_FOLDER"] = folder
        }
        // A list that can never agree with itself on its sizes crashes here instead of hanging.
        app.launchArguments = ["-UICollectionViewFeedbackLoopDebuggingThreshold", "60"] + arguments
        app.launch()
    }

    func shot(_ name: String) {
        // An open iPhone Duo has two screens, and the outer one is dark.
        let s = XCUIScreen.screens.map { $0.screenshot() }.max { $0.image.size.width * $0.image.size.height < $1.image.size.width * $1.image.size.height }!
        let a = XCTAttachment(screenshot: s)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if let folder = env["SHOTS"] { try? s.pngRepresentation.write(to: URL(filePath: folder).appending(path: (env["DEVICE"].map { $0 + "-" } ?? "") + name + ".png")) }
    }

    func wait(_ e: XCUIElement, _ seconds: Double = 20, file: StaticString = #filePath, line: UInt = #line) {
        if !e.waitForExistence(timeout: seconds) {
            shot("failed-" + (name.split(separator: " ").last.map { String($0.dropLast()) } ?? ""))
            XCTFail("\(e) never showed up", file: file, line: line)
        }
    }

    func until(_ what: String, _ seconds: Double = 6, file: StaticString = #filePath, line: UInt = #line, _ ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: seconds)
        while !ok() {
            if Date() > end {
                shot("failed-" + (name.split(separator: " ").last.map { String($0.dropLast()) } ?? ""))
                return XCTFail(what, file: file, line: line)
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
    }

    func check(_ ok: Bool, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        if !ok { shot("failed-" + (name.split(separator: " ").last.map { String($0.dropLast()) } ?? "")) }
        XCTAssertTrue(ok, what, file: file, line: line)
    }

    func settle(_ seconds: Double = 1.2) { Thread.sleep(forTimeInterval: seconds) }

    /// There's room for the sidebar, shown or not.
    var wide: Bool { toggle.exists }
    var toggle: XCUIElement { app.buttons["sidebar-button"] }
    var sidebarShown: Bool { toggle.exists && toggle.label == "Hide sidebar" }
    var bar: XCUIElement { app.otherElements["bar"] }
    var sheetOpen: Bool { app.buttons["close-tabs"].exists }

    func openTabs() {
        if sidebarShown || sheetOpen { return }
        wait(app.buttons["tabs"])
        app.buttons["tabs"].tap()
        wait(app.buttons["New tab"])
        settle(0.5)
    }

    /// A tab, tile or folder in the list (not the page's name in the bar).
    func row(_ name: String) -> XCUIElement { app.collectionViews.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", name)).firstMatch }

    func go(_ text: String) {
        let field = app.textFields["address"]
        wait(field)
        field.typeText(text + "\n")
    }

    func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }

    func drag(_ a: XCUICoordinate, _ b: XCUICoordinate, press: Double = 0.02, speed: XCUIGestureVelocity = 700, hold: Double = 0.02) {
        a.press(forDuration: press, thenDragTo: b, withVelocity: speed, thenHoldForDuration: hold)
    }

    /// Picks something up with a short press, carries it, and lets go after `hold` seconds. Held longer, its menu opens.
    func carry(_ a: XCUIElement, to b: XCUICoordinate, hold: Double = 0.6) { drag(a.middle, b, press: 0.6, speed: 260, hold: hold) }
}

extension XCUIElement {
    @MainActor var middle: XCUICoordinate { at(0.5, 0.5) }
    @MainActor func at(_ x: Double, _ y: Double) -> XCUICoordinate { coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
}
import XCTest

/// What every walk through the app needs: launching it with its own data, finding things, and keeping screenshots.
///
///     TEST_RUNNER_SHOTS=<folder> TEST_RUNNER_SYNC=<demo sync folder> xcodebuild test …
///
/// Without SYNC, the tests that need another device's tabs are skipped.
@MainActor class Walk: XCTestCase {
    var app: XCUIApplication!
    let env = ProcessInfo.processInfo.environment

    override func setUp() async throws { continueAfterFailure = false }

    func launch(_ profile: String, fresh: Bool = true, welcomed: Bool = true, synced: Bool = true, open: [String] = [], arguments: [String] = []) throws {
        app = XCUIApplication()
        app.launchEnvironment["VALERIE_PROFILE"] = profile
        if fresh { app.launchEnvironment["VALERIE_FRESH"] = "1" }
        if welcomed { app.launchEnvironment["VALERIE_WELCOMED"] = "1" }
        if !open.isEmpty { app.launchEnvironment["VALERIE_OPEN"] = open.joined(separator: " ") }
        if synced {
            guard let folder = env["SYNC"] else { throw XCTSkip("no demo sync folder") }
            app.launchEnvironment["VALERIE_SYNC_FOLDER"] = folder
        }
        // A list that can never agree with itself on its sizes crashes here instead of hanging.
        app.launchArguments = ["-UICollectionViewFeedbackLoopDebuggingThreshold", "60"] + arguments
        app.launch()
    }

    func shot(_ name: String) {
        // An open iPhone Duo has two screens, and the outer one is dark.
        let s = XCUIScreen.screens.map { $0.screenshot() }.max { $0.image.size.width * $0.image.size.height < $1.image.size.width * $1.image.size.height }!
        let a = XCTAttachment(screenshot: s)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if let folder = env["SHOTS"] { try? s.pngRepresentation.write(to: URL(filePath: folder).appending(path: (env["DEVICE"].map { $0 + "-" } ?? "") + name + ".png")) }
    }

    func wait(_ e: XCUIElement, _ seconds: Double = 20, file: StaticString = #filePath, line: UInt = #line) {
        if !e.waitForExistence(timeout: seconds) {
            shot("failed-" + (name.split(separator: " ").last.map { String($0.dropLast()) } ?? ""))
            XCTFail("\(e) never showed up", file: file, line: line)
        }
    }

    func until(_ what: String, _ seconds: Double = 6, file: StaticString = #filePath, line: UInt = #line, _ ok: () -> Bool) {
        let end = Date(timeIntervalSinceNow: seconds)
        while !ok() {
            if Date() > end {
                shot("failed-" + (name.split(separator: " ").last.map { String($0.dropLast()) } ?? ""))
                return XCTFail(what, file: file, line: line)
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
    }

    func check(_ ok: Bool, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        if !ok { shot("failed-" + (name.split(separator: " ").last.map { String($0.dropLast()) } ?? "")) }
        XCTAssertTrue(ok, what, file: file, line: line)
    }

    func settle(_ seconds: Double = 1.2) { Thread.sleep(forTimeInterval: seconds) }

    /// There's room for the sidebar, shown or not.
    var wide: Bool { toggle.exists }
    var toggle: XCUIElement { app.buttons["sidebar-button"] }
    var sidebarShown: Bool { toggle.exists && toggle.label == "Hide sidebar" }
    var bar: XCUIElement { app.otherElements["bar"] }
    var sheetOpen: Bool { app.buttons["Close"].exists }

    func openTabs() {
        if sidebarShown || sheetOpen { return }
        wait(app.buttons["tabs"])
        app.buttons["tabs"].tap()
        wait(app.buttons["New tab"])
        settle(0.5)
    }

    /// A tab, tile or folder in the list (not the page's name in the bar).
    func row(_ name: String) -> XCUIElement { app.collectionViews.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", name)).firstMatch }

    func go(_ text: String) {
        let field = app.textFields["address"]
        wait(field)
        field.typeText(text + "\n")
    }

    func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)) }

    func drag(_ a: XCUICoordinate, _ b: XCUICoordinate, press: Double = 0.02, speed: XCUIGestureVelocity = 700, hold: Double = 0.02) {
        a.press(forDuration: press, thenDragTo: b, withVelocity: speed, thenHoldForDuration: hold)
    }

    /// Picks something up with a short press, carries it, and lets go after `hold` seconds. Held longer, its menu opens.
    func carry(_ a: XCUIElement, to b: XCUICoordinate, hold: Double = 0.6) { drag(a.middle, b, press: 0.65, speed: 260, hold: hold) }
}

extension XCUIElement {
    @MainActor var middle: XCUICoordinate { at(0.5, 0.5) }
    @MainActor func at(_ x: Double, _ y: Double) -> XCUICoordinate { coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
}
