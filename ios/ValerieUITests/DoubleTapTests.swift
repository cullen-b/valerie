import XCTest

/// Two quick taps on a control open the command bar, empty; one tap still does what it always did.
@MainActor final class DoubleTapTests: Walk {
    private let page = "data:text/html," + "<meta name=viewport content='width=device-width'><h1>A page</h1>".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    private var field: XCUIElement { app.textFields["address"] }

    private func begin(_ settings: String? = nil) throws {
        // Settings only count without the synced ones.
        try launch("twice", synced: settings == nil, open: [page], settings: settings)
        wait(app.webViews.staticTexts["A page"], 40)
        settle()
    }

    private func twice(_ e: XCUIElement) {
        let f = e.frame
        pair(f.midX, f.midY)
    }

    /// About 0.2 seconds apart, as a finger does it. Those touches don't turn with an open iPhone Duo's screen, so XCTest's own there.
    private func pair(_ x: CGFloat, _ y: CGFloat) {
        if env["DEVICE"]?.hasPrefix("open") == true { point(x, y).doubleTap() } else { twoTaps(CGPoint(x: x, y: y)) }
    }

    /// Open, empty and ready to type.
    private func expectSearch(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
        until("\(what): no command bar", 8, file: file, line: line) { self.field.exists }
        settle()
        let text = field.value as? String ?? ""
        check(text.isEmpty || text == field.placeholderValue, "\(what): the field says \(text)", file: file, line: line)
        check(app.keyboards.firstMatch.exists, "\(what): no keyboard", file: file, line: line)
        check(!app.buttons["Share"].exists, "\(what): it’s still about this page", file: file, line: line)
        field.typeText("zebra")
        // A busy simulator shows the typed text a moment later.
        until("\(what): typing went elsewhere", 5, file: file, line: line) { self.field.value as? String == "zebra" }
    }

    private func dismiss() {
        // Beside the panel, which can be as tall as the room above the keyboard.
        point(3, app.windows.firstMatch.frame.height * 0.3).tap()
        until("the command bar stays") { !self.field.exists }
        settle()
    }

    func testOnTheAddress() throws {
        try begin()
        let sidebar = sidebarShown, address = sidebar ? app.buttons["search-sidebar"] : app.buttons["search"].firstMatch
        twice(address)
        expectSearch("the address")
        shot("twice-address")
        dismiss()
        check(sidebarShown == sidebar && app.webViews.staticTexts["A page"].exists, "something else changed")
        address.tap()
        until("one tap no longer asks for this page’s address") { (self.field.value as? String ?? "").hasPrefix("data:") }
        dismiss()
    }

    func testOnTheListsButton() throws {
        try begin()
        let side = toggle.exists, button = side ? toggle : app.buttons["tabs"].firstMatch
        func open() -> Bool { side ? sidebarShown : sheetOpen }
        for was in [open(), !open()] {
            if open() != was {
                button.tap(); settle(1.5)
            }
            // The sheet of an iPhone covers the tab count.
            let f = button.frame, sheet = app.descendants(matching: .any)["sheet"].firstMatch
            guard side || !was || !sheet.frame.contains(CGPoint(x: f.midX, y: f.midY)) else { break }
            check(open() == was, "one tap no longer moves the list")
            twice(button)
            expectSearch("the list’s button, list \(was ? "open" : "away")")
            check(open() == was, "the list was \(was ? "open" : "away") and isn’t any more")
            shot("twice-list-\(was)")
            dismiss()
            check(open() == was, "the list changed afterwards")
        }
        guard side else { return }
        // Two slow taps are two taps.
        let was = open()
        let f = button.frame
        for _ in 0..<2 { point(f.midX, f.midY).tap(); settle(0.5) }
        settle(1.5)
        check(!field.exists && open() == was, "two slow taps didn’t open and close it")
    }

    func testOnBlankSpace() throws {
        try begin()
        openTabs()
        settle()
        let space = currentSpace, line = todayLine.frame
        print("TWICE line \(line) New Tab \(row("New Tab").frame) at \(app.collectionViews.firstMatch.frame)")
        shot("twice-before")
        pair(line.midX, line.midY)
        expectSearch("blank space")
        check(sidebarShown || sheetOpen, "the list went away")
        shot("twice-blank")
        dismiss()
        check(currentSpace == space, "the space changed")
        // One tap there does nothing, and a folder still folds twice.
        point(line.midX, line.midY).tap()
        settle(0.8)
        check(!field.exists, "one tap opens the command bar")
        let folder = row("Trips").frame
        pair(folder.midX, folder.midY)
        settle()
        check(!field.exists, "two taps on a folder open the command bar")
    }

    func testOff() throws {
        try begin("mobile: {double_tap_controls: off}")
        openTabs()
        settle()
        let line = todayLine.frame
        pair(line.midX, line.midY)
        settle()
        check(!field.exists, "two taps on blank space still open the command bar")
    }
}
