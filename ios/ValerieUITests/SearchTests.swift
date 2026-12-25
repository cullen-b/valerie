import XCTest

/// The search field, and the Mobile space's tiles, in whatever shape the device has.
@MainActor final class SearchTests: Walk {
    private var field: XCUIElement { app.textFields["address"] }

    /// Opens the search field, from the bar or the start page. With a page open, the bar shows its site's name. An open iPhone Duo
    /// on its side has the address in a sidebar that's away, and New tab in the strip.
    private func openSearch(on site: String? = nil) {
        let buttons = [app.buttons["Search or go to a site"].firstMatch] + (site.map { [bar.buttons[$0].firstMatch, app.otherElements["sidebar"].buttons[$0].firstMatch, bar.buttons["New tab"].firstMatch] } ?? [])
        let window = app.windows.firstMatch.frame.insetBy(dx: -1, dy: -1)
        func there(_ b: XCUIElement) -> Bool { b.exists && window.contains(b.frame) }
        until("no way to search") { buttons.contains(where: there) }
        buttons.first(where: there)?.tap()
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
        check(p.insetBy(dx: -0.5, dy: -0.5).contains(f), "the panel cuts the field off \(when): \(f) in \(p)", file: file, line: line)
        // An upright iPhone has the clock up there.
        check(p.minY >= (w.width < 450 && w.height > 750 ? 44 : 11.5), "the panel is too close to the top \(when): \(p)", file: file, line: line)
        check(p.maxY <= k.minY - 7.5 || !p.intersects(k), "the panel runs into the keyboard \(when): \(p), keyboard \(k)", file: file, line: line)
        check(f.maxY <= k.minY + 0.5 || !f.intersects(k), "the keyboard covers the field \(when): \(f), keyboard \(k)", file: file, line: line)
    }

    /// A site's name or a bang searches there, a question can go to an AI, and what you typed stays a search.
    func testSitesAndAI() throws {
        try launch("sites", mobile: "search_suggestions: false")
        openSearch()
        func row(_ words: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "identifier IN {'result', 'best-result'} AND label CONTAINS %@", words)).firstMatch }
        func type(_ t: String) {
            if app.buttons["Clear text"].exists { app.buttons["Clear text"].tap() }
            field.typeText(t)
        }
        type("youtube cat videos")
        wait(row("Search YouTube"))
        check(app.buttons["best-result"].label.contains("youtube cat videos"), "the first row is no longer what you typed: \(app.buttons["best-result"].label)")
        shot("search-site")
        type("!gh next.js")
        until("the bang isn’t the first row") { self.app.buttons["best-result"].label.contains("GitHub") }
        shot("search-bang")
        type("why is the sky blue")
        wait(row("Ask ChatGPT"))
        shot("search-ask")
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

    /// However long the list is, a tap above the panel closes it, and so does the x.
    func testAlwaysAWayOut() throws {
        XCUIDevice.shared.orientation = .portrait
        try start("wayout", open: "abcdefghijkl".map { "https://\($0).example.com/" })
        openSearch(on: "a.example.com")
        checkField("with a long list")
        let p = app.otherElements["command-bar"].frame
        check(p.minY >= 52, "no room to tap above the panel: \(p)")
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: p.midX, dy: p.minY - 22)).tap()
        until("a tap above the panel didn't close it") { !field.exists }
        settle()
        openSearch(on: "a.example.com")
        app.buttons["close-search"].tap()
        until("the x didn't close it") { !field.exists }
    }

    /// The same on every screen: the field by the keys, saved sites right above it, then the list with the best result lowest.
    func testFieldByTheKeyboard() throws {
        try start("low")
        openSearch()
        checkField("empty")
        let saved = app.buttons.matching(identifier: "saved-tile"), rows = app.buttons.matching(identifier: "result"), p = app.otherElements["command-bar"]
        until("no saved sites by the field") { saved.count > 3 }
        let first = saved.firstMatch.frame, low = saved.allElementsBoundByIndex.map(\.frame.maxY).max() ?? 0
        check(p.frame.contains(first) && low <= field.frame.minY + 1 && field.frame.minY - low < 24, "the saved sites aren't right above the field: \(first), field \(field.frame)")
        check(field.frame.maxY > p.frame.maxY - 12, "the field isn't at the bottom: \(field.frame) in \(p.frame)")
        if rows.count > 0 {
            let end = rows.allElementsBoundByIndex.map(\.frame.maxY).max() ?? 0
            check(end <= first.minY + 1 && first.minY - end < 24, "the list doesn't end at the saved sites: \(end), \(first)")
        }
        field.typeText("wiki")
        until("no best result") { best.exists }
        checkField("with a match")
        check(saved.count == 0, "the saved sites are still there")
        check(best.frame.maxY <= field.frame.minY + 1 && field.frame.minY - best.frame.maxY < 24, "the best result isn't next to the field: \(best.frame), \(field.frame)")
    }

    /// An iPad's small keyboard floats over the page, so the field goes to the top, out of its way.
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

    // MARK: what Return does, and the Mobile space's tiles

    private var tiles: XCUIElementQuery { app.buttons.matching(identifier: "tile") }
    private var names: [String] { tiles.allElementsBoundByIndex.map(\.label) }
    private var best: XCUIElement { app.buttons["best-result"].firstMatch }

    /// The Mobile space's start page, with its first tiles.
    private func start(_ profile: String, open: [String] = []) throws {
        XCUIDevice.shared.orientation = .portrait
        try launch(profile, open: open, undoStays: 30, space: "Mobile", settings: withTiles)
        // The sidebar has no save button.
        if !open.isEmpty { showBar() }
        if open.isEmpty { until("no tiles", 20) { tiles.count > 3 } } else { wait(app.buttons["save-page"]) }
        settle()
    }

    private var tilesEnd: CGFloat { tiles.allElementsBoundByIndex.map(\.frame.maxY).max() ?? 0 }

    /// The tiles are right above the bar or the page's own search field, with no buttons in between.
    func testStartPage() throws {
        try start("startpage")
        shot("start")
        check(!app.buttons["Paste"].exists && !app.buttons["Search by voice"].exists, "Paste and Speak are still there")
        let next = app.buttons["start-search"].exists ? app.buttons["start-search"].frame.minY : bar.frame.minY
        check((8...40).contains(next - tilesEnd), "\(next - tilesEnd) points between the tiles and the search field")
    }

    /// A new phone starts without saved sites.
    func testNoTilesAtFirst() throws {
        try launch("notiles", synced: false, space: "Mobile")
        wait(app.buttons["Search or go to a site"].firstMatch)
        settle(2)
        shot("start-new")
        check(tiles.count == 0, "it starts with \(names)")
    }

    func testReturnOpensWhatYouSaved() throws {
        try start("tophit")
        shot("start")
        openSearch()
        until("the saved sites aren't by the field") { app.buttons.matching(identifier: "saved-tile").count > 3 }
        shot("search-empty")
        field.typeText("yout")
        until("not completed: \(String(describing: field.value))") { field.value as? String == "youtube.com" }
        check(best.label.contains("YouTube"), "the first result is \(best.label)")
        shot("search-top-hit")
        // Delete takes the rest away, and then Return searches.
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        until("Delete didn't leave what was typed") { field.value as? String == "yout" }
        check(best.label.contains("Search"), "the first result is \(best.label)")
        field.typeText("u")
        until("not completed again") { field.value as? String == "youtube.com" }
        field.typeText("\n")
        until("the tile didn't open", 10) { !field.exists && tiles.count == 0 }
    }

    /// The rest that was filled in never gets into something else that you type.
    func testTypingOn() throws {
        try start("typing")
        openSearch()
        field.typeText("youtube tricks")
        until("typed over: \(String(describing: field.value))") { field.value as? String == "youtube tricks" }
        check(best.label.contains("Search"), "the first result is \(best.label)")
    }

    func testASavedTileFromTheSearchField() throws {
        try start("bytile")
        openSearch()
        // A low screen shows only the first few.
        let tile = app.buttons.matching(identifier: "saved-tile").firstMatch
        wait(tile)
        tile.tap()
        until("the saved site didn't open", 10) { !field.exists && tiles.count == 0 }
    }

    func testPaste() throws {
        UIPasteboard.general.string = "https://example.org/pasted"
        try start("paste")
        openSearch()
        let paste = app.buttons["Paste"].firstMatch
        wait(paste)
        shot("search-paste")
        paste.tap()
        until("nothing was pasted", 10) { !field.exists && tiles.count == 0 }
    }

    func testSaveAndUndo() throws {
        try start("save", open: ["https://example.org/a/page"])
        let save = app.buttons["save-page"].firstMatch
        check(save.label == "Save to Mobile", save.label)
        save.tap()
        until("not saved") { save.label == "Remove from Mobile" }
        shot("saved")
        wait(app.buttons["Undo"])
        app.buttons["Undo"].tap()
        until("Undo didn't take it out") { save.label == "Save to Mobile" }
        save.tap()
        until("not saved again") { save.label == "Remove from Mobile" }
        // The space's icon in an iPhone Duo's strip, or the menu of the tab count in the bar at the bottom.
        let icon = bar.buttons["Mobile"].firstMatch
        if icon.exists { icon.tap() } else {
            app.buttons["tabs"].press(forDuration: 0.9)
            wait(app.buttons["Start Page"])
            app.buttons["Start Page"].tap()
        }
        until("its tile isn't there") { names.last?.contains("Example") == true }
        settle()
        shot("saved-tile")
        let undo = app.buttons["Undo"].frame
        check(undo.minY >= tilesEnd && undo.height > 0, "the message covers a tile: \(undo), tiles to \(tilesEnd)")
    }

    func testRearrangeAndRemove() throws {
        try start("tiles")
        let before = names
        carry(tiles.element(boundBy: 0), to: tiles.element(boundBy: 2).middle)
        until("the first tile didn't move: \(names)") { Array(names.prefix(3)) == [before[1], before[2], before[0]] }
        shot("rearranged")
        carry(tiles.element(boundBy: 1), to: point(app.windows.firstMatch.frame.midX, tiles.element(boundBy: 0).frame.minY - 41))
        until("the tile wasn't removed: \(names)") { names.count == before.count - 1 && !names.contains(before[2]) }
        shot("removed")
        wait(app.buttons["Undo"])
        app.buttons["Undo"].tap()
        until("Undo didn't bring it back") { names.count == before.count }
        // Let go over nothing: everything stays, and nothing opens.
        let now = names
        carry(tiles.element(boundBy: 0), to: point(app.windows.firstMatch.frame.midX, 130))
        settle()
        check(names == now, "let go in the middle of nowhere: \(names)")
        tiles.element(boundBy: 0).press(forDuration: 1.2)
        wait(app.buttons["Remove"])
        shot("tile-menu")
    }

    /// How long things take with 2,000 pages in the history; the app writes the numbers to its log, under "speed". The history
    /// is put in place by whoever runs the tests, because the start makes a new one.
    func testSearchSpeed() throws {
        for _ in 0..<5 {
            try launch("speed", fresh: false)
            settle(1.5)
            openSearch()
            settle(0.5)
            field.typeText("garden kyoto")
            settle(1.5)
            app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 3, dy: 300)).tap()
            until("the field is still open") { !self.field.exists }
            settle(0.8)
            app.terminate()
        }
    }
}
