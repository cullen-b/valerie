import XCTest

/// Two quick taps on a saved tab open its menu, or with `double_tap_saved_tab: close` close its page and keep the tab. The app syncs with a computer made up here, whose saved tabs are pages
/// of a small server that knows what was loaded: a closed tab asks for its page again, and an open one doesn't.
@MainActor final class SavedTapTests: Walk {
    private var site: Site!
    private var folder: URL!
    /// How long a tap waits for a second one.
    private var pause = 0.3
    private let names = ["Pinned one", "Pinned two", "Kept one", "Kept two", "Kyoto", "Porto", "Favorite", "Mobile one", "Mobile two", "New one", "New two"]
    private func path(_ name: String) -> String { "/" + name.lowercased().replacingOccurrences(of: " ", with: "-") }

    private func begin(_ settings: String = ", double_tap_saved_tab: close", space: String = "Personal", open: Bool = true) async throws {
        func page(_ name: String) -> String { "<meta name=viewport content='width=device-width'><title>\(name)</title><body style='font:24px system-ui;padding:24px'>" + String(repeating: "<p>This is \(name)</p>", count: 12) }
        site = try await Site(main: page("Start"), more: Dictionary(uniqueKeysWithValues: names.map { (path($0), page($0)) }))
        folder = FileManager.default.temporaryDirectory.appending(path: "saved-" + UUID().uuidString)
        let devices = folder.appending(path: "devices"), address = site.address
        try FileManager.default.createDirectory(at: devices, withIntermediateDirectories: true)
        let config = "sync: {encrypt: false}\nspaces: [{name: Personal}, {name: Work}]\nmobile: {tour: false, live_tabs: 12, space: {sites: ['\(address)/mobile-one', '\(address)/mobile-two']}\(settings)}\n"
        try Data(config.utf8).write(to: folder.appending(path: "config.yaml"))
        func tab(_ name: String) -> String { "{\"type\":\"tab\",\"title\":\"\(name)\",\"url\":\"\(address)\(path(name))\",\"custom_title\":null}" }
        let mac = """
        {"device":"Test Mac","id":"0123456789ab","updated":1,"favorites":[\(tab("Favorite"))],"favorites_modified":1765000000,
         "spaces":[{"name":"Personal","pinned":[],"tabs":[],"modified":1765000000,"tree":[\(tab("Pinned one")),\(tab("Pinned two"))],
         "kept":[\(tab("Kept one")),\(tab("Kept two")),{"type":"folder","name":"Trips","children":[\(tab("Kyoto")),\(tab("Porto"))]}]}]}
        """
        try Data(mac.utf8).write(to: devices.appending(path: "0123456789ab.json"))
        app = XCUIApplication()
        app.launchEnvironment = ["VALERIE_PROFILE": "saved", "VALERIE_FRESH": "1", "VALERIE_WELCOMED": "1", "VALERIE_SPACE": space,
                                 "VALERIE_SETTINGS": config, "VALERIE_SYNC_FOLDER": folder.path,
                                 "VALERIE_HAPTICS": folder.appending(path: "felt").path]
        if open { app.launchEnvironment["VALERIE_OPEN"] = address + "/" }
        app.launch()
        wait(bar.exists ? bar : app.buttons["search"].firstMatch, 40)
        if open { wait(text("Start"), 20) }
        settle(2.5)
    }

    private func text(_ name: String) -> XCUIElement { app.webViews.staticTexts["This is \(name)"].firstMatch }
    private func loads(_ name: String) -> Int { site.asked.count { $0.path == path(name) } }
    private var felt: [String] { ((try? String(contentsOf: folder.appending(path: "felt"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    private var listOpen: Bool { sidebarShown || sheetOpen }
    private var barOpen: Bool { app.textFields["address"].exists }

    /// Where its row is, once it's in view: a closed iPhone Duo shows only a part of the list.
    private func middle(_ name: String) -> CGPoint {
        let list = app.descendants(matching: .any)[sheetOpen ? "sheet" : "sidebar"].firstMatch.frame, top = list.minY + 60, end = min(list.maxY, app.windows.firstMatch.frame.maxY) - 90
        for i in 0..<8 {
            // A row far out of view isn't there at all: first down to the end, then up.
            let y = row(name).exists ? row(name).frame.midY : i < 3 ? end + 150 : top - 150
            if y > top && y < end { break }
            let way: CGFloat = y >= end ? -1 : 1, from = way < 0 ? end - 10 : top + 60
            drag(point(list.midX, from), point(list.midX, from + way * min(abs(y - (way < 0 ? end : top)) + 50, end - top - 80)), speed: 300, hold: 0.3)
            settle(0.8)
        }
        let f = row(name).frame
        check(f.midY > top - 20 && f.midY < end + 20, "\(name) is at \(f), out of view in \(list)")
        return CGPoint(x: f.midX, y: f.midY)
    }

    /// An open iPhone Duo's screen is turned, and played touches don't turn with it.
    private var turned: Bool { wide && UIDevice.current.userInterfaceIdiom == .phone }
    /// Two quick taps, as XCTest does them: played one by one they come 0.28 seconds apart.
    private func pair(_ ready: () -> CGPoint) {
        let p = ready()
        point(p.x, p.y).doubleTap()
    }

    private func list() { openTabs(); if row("Trips").exists, !row("Kyoto").exists { row("Trips").tap(); settle() } }
    private func putListAway() { if sheetOpen { app.buttons["close-tabs"].firstMatch.at(0.3, 0.08).tap(); until("the list stays") { !self.sheetOpen }; settle() } }

    /// One tap, from the list.
    private func visit(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        list()
        let p = middle(name)
        point(p.x, p.y).tap()
        // A second tap could still come.
        settle(pause + 0.3)
        putListAway()
        until("one tap doesn’t open \(name)", 15, file: file, line: line) { self.text(name).exists }
        settle(0.8)
    }

    private func expect(_ name: String, closed: Bool, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let before = loads(name)
        visit(name, file: file, line: line)
        settle(0.5)
        print("SAVED \(what): \(name) asked for its page \(loads(name) - before) times")
        check((loads(name) > before) == closed, "\(what): \(name) was \(closed ? "still open" : "closed")", file: file, line: line)
    }

    /// Its page is open, another one is on screen: two taps close it, and everything else is as it was.
    private func closes(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        var f = CGRect.zero, before = 0
        pair {
            visit(name, file: file, line: line)
            visit("Start", file: file, line: line)
            list()
            let p = middle(name)
            (f, before) = (row(name).frame, felt.count)
            shot("saved-\(path(name).dropFirst())-1-before")
            return p
        }
        settle(1.8)
        shot("saved-\(path(name).dropFirst())-2-after")
        let now = row(name).frame, hand = Array(felt.dropFirst(before))
        print("SAVED \(name): list \(listOpen), from \(f) to \(now), felt \(hand)")
        check(listOpen && !barOpen, "\(name): list \(listOpen), command bar \(barOpen)", file: file, line: line)
        check(row(name).exists && abs(now.midY - f.midY) < 3, "\(name) moved from \(f) to \(now)", file: file, line: line)
        let selected = row(name).isSelected
        _ = middle("Start")
        check(row("Start").isSelected && !selected, "\(name): another tab is on screen", file: file, line: line)
        XCTAssertEqual(hand, ["snap"], "\(name)", file: file, line: line)
        putListAway()
        check(text("Start").exists, "\(name): the page before isn’t back", file: file, line: line)
        expect(name, closed: true, "two taps", file: file, line: line)
    }

    /// The menu, with nothing changed behind it. Its Close Tab closes the page of any saved tab, and the tab stays.
    func testMenu() async throws {
        try await begin("")
        for name in ["Pinned one", "Favorite", "Kept one", "Porto"] {
            pair {
                visit(name)
                visit("Start")
                list()
                return middle(name)
            }
            wait(app.buttons["Close Tab"], 5)
            shot("saved-\(path(name).dropFirst())-menu")
            check(app.buttons["Share…"].exists == false && listOpen && !barOpen, "\(name): list \(listOpen), command bar \(barOpen)")
            app.buttons["Close Tab"].tap()
            settle(1.5)
            check(listOpen && row(name).exists, "\(name): the tab or the list is gone")
            _ = middle("Start")
            check(row("Start").isSelected, "\(name): another tab is on screen")
            putListAway()
            check(text("Start").exists, "\(name): the page before isn’t there")
            expect(name, closed: true, "Close Tab in the menu")
        }
    }

    /// Its page was closed, and stays so.
    func testMenuOfAClosedOne() async throws {
        try await begin("")
        pair {
            if app.buttons["Copy Link"].exists { point(3, 30).tap(); settle() }
            list()
            return middle("Kept two")
        }
        wait(app.buttons["Copy Link"], 5)
        shot("saved-closed-menu")
        check(!app.buttons["Close Tab"].exists && listOpen, "a closed tab offers to close, or the list is gone")
        app.buttons["Copy Link"].tap()
        settle()
        putListAway()
        check(text("Start").exists, "the page before isn’t there")
        expect("Kept two", closed: true, "two taps for the menu")
    }

    /// A long wait, so that the test can see it: one tap loads the page while the list stays, and then goes there. Another tab's tap takes over.
    func testTheWait() async throws {
        pause = 2
        try await begin(", double_tap_wait: 2")
        list()
        let p = middle("Kept two"), began = Date()
        point(p.x, p.y).tap()
        let open = listOpen
        while loads("Kept two") == 0, Date().timeIntervalSince(began) < 6 { settle(0.05) }
        let asked = site.asked.first { $0.path == path("Kept two") }?.at
        until("one tap doesn’t open it") { self.text("Kept two").exists && !self.sheetOpen }
        print("SAVED the wait: asked for after \(asked?.timeIntervalSince(began) ?? -1) s, on screen after \(Date().timeIntervalSince(began)) s")
        check(open, "the list went at once")
        // A simulator takes about 1.7 seconds to ask for a page, so one that only starts to load when it is shown asks after 3.7.
        check(asked.map { $0.timeIntervalSince(began) < 3 } == true, "the page didn’t load during the wait")
        check(loads("Kept two") == 1, "it loaded \(loads("Kept two")) times")
        settle()
        list()
        let a = middle("Pinned two"), b = middle("Pinned one")
        for q in [a, b] { if turned { point(q.x, q.y).tap() } else { taps(q, times: 1, every: 0) } }
        until("the second tab doesn’t open") { self.text("Pinned one").exists }
        settle(1.5)
        check(text("Pinned one").exists && !text("Pinned two").exists, "it went on to the first tab")
        expect("Pinned two", closed: true, "a tap that another one took over")
    }

    func testMenuOnTheStartPage() async throws {
        try await begin("", space: "Mobile", open: false)
        let tiles = app.buttons.matching(identifier: "tile")
        until("no tiles", 20) { tiles.count == 2 }
        let f = tiles.element(boundBy: 0).frame
        pair {
            if app.buttons["Copy Link"].exists { point(3, 30).tap(); settle() }
            return CGPoint(x: f.midX, y: f.midY)
        }
        wait(app.buttons["Remove"], 5)
        shot("saved-tile-menu")
        check(tiles.count == 2 && !text("Mobile one").exists && !barOpen, "the start page isn’t there")
    }

    /// Goes to a page from the address in the bar.
    private func go(to name: String) {
        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1'")).firstMatch.tap()
        wait(app.textFields["address"])
        settle()
        app.textFields["address"].typeText(site.address + path(name) + "\n")
        until("\(name) doesn’t open", 15) { !self.barOpen && self.text(name).exists }
        settle()
    }

    /// From a saved tab the address opens a new tab, and the saved one stays on its page. From any other tab it goes there itself.
    func testAddressOnASavedTab() async throws {
        try await begin("")
        visit("Pinned one")
        go(to: "New one")
        list()
        _ = middle("New one")
        check(row("New one").isSelected, "the new tab isn’t on screen")
        shot("saved-address-new-tab")
        putListAway()
        expect("Pinned one", closed: false, "the address opened a new tab")
        visit("New one")
        go(to: "New two")
        list()
        _ = middle("New two")
        check(row("New two").exists && !row("New one").exists, "an ordinary tab didn’t go there itself")
    }

    func testAddressChangesASavedTab() async throws {
        try await begin(", address_on_saved_tab: this_tab")
        visit("Pinned one")
        let count = app.buttons["tabs"].label
        go(to: "New one")
        check(app.buttons["tabs"].label == count, "a new tab opened: \(app.buttons["tabs"].label), not \(count)")
    }

    func testPinned() async throws {
        try await begin()
        closes("Pinned one")
        closes("Favorite")
    }

    func testKept() async throws {
        try await begin()
        closes("Kept one")
    }

    func testInAFolder() async throws {
        try await begin()
        closes("Porto")
    }

    /// It was closed: two taps open it, and the second does nothing to the page that came under the finger.
    func testAClosedOneOpens() async throws {
        try await begin()
        for name in ["Pinned two", "Kept two"] {
            list()
            let p = middle(name)
            point(p.x, p.y).doubleTap()
            settle(2)
            check(!sheetOpen && !barOpen, "\(name): sheet \(sheetOpen), command bar \(barOpen)")
            until("two taps don’t open \(name)", 15) { self.text(name).exists }
            check(loads(name) == 1, "\(name) loaded \(loads(name)) times")
            visit("Start")
            expect(name, closed: false, "two taps on a closed one")
        }
    }

    /// The page you're on closes as its − does: the tab used last in Today comes up, and the list stays.
    func testTheOneOnScreen() async throws {
        try await begin()
        pair {
            visit("Kept one")
            list()
            return middle("Kept one")
        }
        settle(1.8)
        check(listOpen && row("Kept one").exists, "the list or the tab is gone")
        _ = middle("Start")
        check(row("Start").isSelected, "it isn’t on Start")
        expect("Kept one", closed: true, "two taps on the one on screen")
    }

    func testOnTheMobileStartPage() async throws {
        try await begin(space: "Mobile", open: false)
        let tiles = app.buttons.matching(identifier: "tile")
        until("no tiles", 20) { tiles.count == 2 }
        let f = tiles.element(boundBy: 0).frame, p = CGPoint(x: f.midX, y: f.midY)
        func startPage() {
            openTabs()
            row("New Tab").tap()
            until("no command bar") { self.barOpen }
            settle()
            // Beside the panel, which can be as tall as the room above the keyboard.
            point(3, app.windows.firstMatch.frame.height * 0.3).tap()
            until("the command bar stays") { !self.barOpen }
            settle()
        }
        // It was closed, so these two only open it.
        point(p.x, p.y).doubleTap()
        until("two taps don’t open the tile", 15) { self.text("Mobile one").exists }
        settle()
        check(!barOpen && loads("Mobile one") == 1, "command bar \(barOpen), \(loads("Mobile one")) loads")
        var before = 0
        pair {
            if text("Mobile one").exists { startPage() }
            before = felt.count
            shot("saved-tile-1-before")
            return p
        }
        settle(1.8)
        shot("saved-tile-2-after")
        check(tiles.count == 2 && !text("Mobile one").exists && !barOpen, "\(tiles.count) tiles, page \(text("Mobile one").exists), command bar \(barOpen)")
        XCTAssertEqual(Array(felt.dropFirst(before)), ["snap"])
        point(p.x, p.y).tap()
        until("one tap doesn’t open the tile", 15) { self.text("Mobile one").exists }
        settle()
        check(loads("Mobile one") == 2, "the tile’s page was still open")
    }

    /// The − is there while the page is open. It closes the page, and the tab stays.
    func testMinus() async throws {
        try await begin("")
        visit("Kept one")
        visit("Start")
        list()
        let y = middle("Kept one").y, minus = app.buttons["Close Kept one"].firstMatch
        wait(minus)
        check(abs(minus.frame.midY - y) < 6 && minus.frame.width > 43.9 && minus.frame.height > 43.9, "the − is at \(minus.frame), its row at \(y)")
        check(!app.buttons["Close Kept two"].exists, "a closed tab has a −")
        shot("saved-minus-1-open")
        minus.tap()
        until("the − stays") { !minus.exists }
        shot("saved-minus-2-closed")
        check(row("Kept one").exists && listOpen, "the tab or the list is gone")
        putListAway()
        check(text("Start").exists, "another tab is on screen")
        expect("Kept one", closed: true, "the −")
        // On screen itself: another tab takes its place.
        list()
        _ = middle("Kept one")
        minus.tap()
        until("the − of the tab on screen stays") { !minus.exists }
        check(row("Kept one").exists && !row("Kept one").isSelected, "it’s still the tab on screen, or gone")
    }

    func testNoMinus() async throws {
        try await begin(", minus_for_saved_tabs: false")
        visit("Kept one")
        list()
        _ = middle("Kept one")
        check(!app.buttons["Close Kept one"].exists, "the − is there with its setting off")
    }

    func testOff() async throws {
        try await begin(", double_tap_saved_tab: off")
        pair {
            visit("Kept one")
            visit("Start")
            list()
            return middle("Kept one")
        }
        settle(2)
        putListAway()
        check(text("Kept one").exists, "it isn’t on screen")
        visit("Start")
        expect("Kept one", closed: false, "with the setting off")
    }

    /// Without the taps on the controls this one still works.
    func testWithoutTheControls() async throws {
        try await begin(", double_tap_saved_tab: close, double_tap_controls: off")
        closes("Kept one")
    }

    /// None of these are two quick taps on one tab.
    func testWhatClosesNothing() async throws {
        try await begin()
        if turned { throw XCTSkip("played touches don’t turn with this screen") }
        visit("Kept two")
        for (what, second) in [("a slow second tap", nil), ("a tap and a long press", [(CGPoint.zero, 0.05), (.zero, 1.3)]), ("a tap and a drag", [(.zero, 0.05), (CGPoint(x: 0, y: -90), 0.4)])] as [(String, [(CGPoint, Double)]?)] {
            visit("Kept one")
            visit("Start")
            list()
            let p = middle("Kept one")
            taps(p, times: 1, every: second == nil ? 0.5 : 0)
            if let second { fingers([second.map { (CGPoint(x: p.x + $0.0.x, y: p.y + $0.0.y), $0.1) }]) } else { taps(p, times: 1) }
            settle(2)
            check(!barOpen, "\(what) opens the command bar")
            shot("saved-" + what.replacingOccurrences(of: " ", with: "-"))
            if app.buttons["Close Tab"].exists { point(3, 30).tap(); settle() }
            visit("Start")
            expect("Kept one", closed: false, what)
        }
        visit("Start")
        list()
        _ = middle("Kept two")
        // Two rows that touch: 12 points from one tap to the other.
        let a = row("Kept one").frame, b = row("Kept two").frame
        taps(CGPoint(x: a.midX, y: a.maxY - 5), times: 1, every: 0)
        taps(CGPoint(x: a.midX, y: b.minY + 5), times: 1, every: 0)
        settle(2)
        print("SAVED two tabs: \(a) and \(b), on screen \(["Start", "Kept one", "Kept two"].filter { text($0).exists })")
        if wide { check(text("Kept two").exists, "the second tab didn’t open") }
        visit("Start")
        expect("Kept one", closed: false, "two tabs")
        expect("Kept two", closed: false, "two tabs")
    }
}
