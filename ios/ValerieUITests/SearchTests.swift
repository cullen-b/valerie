import XCTest

/// The search field and what's around it, in whatever shape the device has.
///
/// A closed iPhone Duo's screenshots are black in here. With TEST_RUNNER_SNAP=<folder>, each stop leaves a `<name>.ask` file
/// there instead and waits until whoever runs the tests has taken the picture (`simctl io … screenshot`) and moved it away.
@MainActor final class SearchTests: Walk {
    private var field: XCUIElement { app.textFields["address"] }

    override func shot(_ name: String) {
        guard let folder = env["SNAP"] else { return super.shot(name) }
        let ask = URL(filePath: folder).appending(path: (env["DEVICE"].map { $0 + "-" } ?? "") + name + ".ask")
        try? Data().write(to: ask)
        for _ in 0..<80 where FileManager.default.fileExists(atPath: ask.path) { Thread.sleep(forTimeInterval: 0.1) }
    }

    /// Opens the search field, from the bar or the start page. With a page open, the bar shows its site's name.
    private func openSearch(on site: String? = nil) {
        let buttons = [app.buttons["Search or go to a site"].firstMatch] + (site.map { [bar.buttons[$0].firstMatch, app.otherElements["sidebar"].buttons[$0].firstMatch] } ?? [])
        until("no way to search") { buttons.contains { $0.exists } }
        buttons.first { $0.exists }?.tap()
        wait(field)
    }

    /// You can always see what you type: the field is on the screen and the keyboard isn't over it. Neither does the panel
    /// around it touch the top of the screen or the keys.
    private func checkField(_ when: String, file: StaticString = #filePath, line: UInt = #line) {
        let keys = app.keyboards.firstMatch
        wait(keys, 8, file: file, line: line)
        settle(0.8)
        let f = field.frame, k = keys.frame, w = app.windows.firstMatch.frame, p = app.otherElements["command-bar"].frame
        print("FIELD \(env["DEVICE"] ?? "") \(when): above \(Int(p.minY)), below \(Int(k.minY - p.maxY)), panel \(p), field \(f), keyboard \(k), window \(w)")
        shot("field-" + when.replacingOccurrences(of: " ", with: "-"))
        check(f.minY >= 0 && f.height > 30 && f.width > 100 && f.minX >= 0 && f.maxX <= w.maxX, "the field is off the screen \(when): \(f) in \(w)", file: file, line: line)
        check(f.height < 90, "the field is stretched \(when): \(f)", file: file, line: line)
        check(p.contains(f), "the panel cuts the field off \(when): \(f) in \(p)", file: file, line: line)
        // An upright iPhone has the clock up there.
        check(p.minY >= (w.width < 450 && w.height > 750 ? 44 : 11.5), "the panel is too close to the top \(when): \(p)", file: file, line: line)
        check(p.maxY <= k.minY - 7.5 || !p.intersects(k), "the panel runs into the keyboard \(when): \(p), keyboard \(k)", file: file, line: line)
        check(f.maxY <= k.minY + 0.5 || !f.intersects(k), "the keyboard covers the field \(when): \(f), keyboard \(k)", file: file, line: line)
    }

    func testFieldAboveKeyboard() throws {
        XCUIDevice.shared.orientation = .portrait
        // Enough tabs for a list that's longer than any screen.
        try launch("field", open: ["https://alpha.example.com/"] + "bcdefghijkl".map { "https://\($0).example.com/" })
        settle(2)
        openSearch(on: "alpha.example.com")
        checkField("before typing")
        field.typeText("exa")
        checkField("while typing")
        // Another keyboard, another height.
        let emoji = app.buttons["Emoji"].exists ? app.buttons["Emoji"] : app.keys["Next keyboard"]
        if emoji.exists {
            emoji.tap()
            checkField("with emoji")
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        settle(1.5)
        checkField("on its side")
        XCUIDevice.shared.orientation = .portrait
        settle(1.5)
        checkField("upright again")
    }

    /// An iPad's small keyboard floats over the page, so the bar has the whole screen, as it does with a hardware keyboard.
    func testFloatingKeyboard() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("only an iPad's keyboard floats") }
        try launch("floating", open: ["https://alpha.example.com/"])
        settle(2)
        openSearch(on: "alpha.example.com")
        wait(app.keyboards.firstMatch, 8)
        let docked = app.keyboards.firstMatch.frame
        app.keyboards.firstMatch.pinch(withScale: 0.4, velocity: -1)
        settle(1.5)
        check(app.keyboards.firstMatch.frame.width < docked.width * 0.7, "the keyboard didn't float: \(app.keyboards.firstMatch.frame)")
        field.typeText("exa")
        checkField("with a floating keyboard")
        app.keyboards.firstMatch.pinch(withScale: 2.5, velocity: 1)
    }
}
