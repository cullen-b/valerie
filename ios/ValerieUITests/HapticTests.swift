import XCTest

/// Nobody can feel a simulator, so the app writes down every feel it plays and these tests read that: which kind at which
/// point, and that the levels of `mobile.haptics` silence the right ones. They bring their own computer to sync with.
@MainActor final class HapticTests: Walk {
    private var folder: URL!
    private let sites = ["https://alpha.example.com/", "https://bravo.example.com/", "https://charlie.example.com/"]

    private func begin(_ level: String = "full", open: [String]? = nil, space: String = "Personal", broken: Bool = false) throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "haptics-" + UUID().uuidString)
        let devices = folder.appending(path: "devices")
        try FileManager.default.createDirectory(at: devices, withIntermediateDirectories: true)
        try Data("sync: {encrypt: false}\nspaces: [{name: Personal}, {name: Work}]\nmobile: {haptics: \(level), tour: false}\n".utf8).write(to: folder.appending(path: "config.yaml"))
        let mac = """
        {"device":"Test Mac","id":"0123456789ab","updated":1,"spaces":[{"name":"Personal","pinned":[],"tabs":[],"modified":1765000000,"tree":[],
         "kept":[{"type":"folder","name":"Trips","children":[{"type":"tab","title":"Kyoto","url":"https://kyoto.example.com/","custom_title":null},
         {"type":"tab","title":"Porto","url":"https://porto.example.com/","custom_title":null}]}]}]}
        """
        try Data(mac.utf8).write(to: devices.appending(path: "0123456789ab.json"))
        app = XCUIApplication()
        app.launchEnvironment = ["VALERIE_PROFILE": "haptics", "VALERIE_FRESH": "1", "VALERIE_WELCOMED": "1",
                                 "VALERIE_SPACE": space, "VALERIE_SETTINGS": withTiles, "VALERIE_UNDO_STAYS": "30", "VALERIE_SYNC_FOLDER": folder.path, "VALERIE_HAPTICS": log.path]
        if open != [] { app.launchEnvironment["VALERIE_OPEN"] = (open ?? sites).joined(separator: " ") }
        app.launch()
        // A pad starts with the sidebar, which has no bar and no search button.
        until("the app never showed its controls", 40) { self.bar.exists || self.app.buttons["search"].firstMatch.exists || self.toggle.exists }
        settle(2.5)
        // From here on, sync can read but not write.
        if broken {
            try FileManager.default.removeItem(at: devices)
            try Data().write(to: devices)
        }
        XCTAssertEqual(felt, [], "it did something to your hand by itself")
    }

    private var log: URL { folder.appending(path: "felt") }
    private var felt: [String] { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }

    /// Everything that is felt while `act` runs and shortly after.
    private func feel(_ after: Double = 0.9, _ act: () -> Void) -> [String] {
        let before = felt.count
        act()
        settle(after)
        return Array(felt.dropFirst(before))
    }

    private func expect(_ want: [String], _ what: String, after: Double = 0.9, line: UInt = #line, _ act: () -> Void) {
        let got = feel(after, act)
        print("FELT \(what): \(got)")
        if got != want { shot("felt-" + what.replacingOccurrences(of: " ", with: "-")) }
        XCTAssertEqual(got, want, what, line: line)
    }

    private var upright: Bool { bar.frame.height > bar.frame.width }
    /// Along the bar towards the next space, or the one before.
    private func alongBar(_ points: CGFloat, speed: XCUIGestureVelocity = 300, hold: Double = 0.3) {
        let a = bar.at(0.5, 0.5).withOffset(upright ? CGVector(dx: 0, dy: points / 2) : CGVector(dx: points / 2, dy: 0))
        drag(a, a.withOffset(upright ? CGVector(dx: 0, dy: -points) : CGVector(dx: -points, dy: 0)), speed: speed, hold: hold)
    }
    /// From the bar into the page.
    private func offBar(_ points: CGFloat, speed: XCUIGestureVelocity = 300, hold: Double = 0.3) {
        let a = bar.middle
        drag(a, a.withOffset(upright ? CGVector(dx: -points, dy: 0) : CGVector(dx: 0, dy: -points)), speed: speed, hold: hold)
    }

    private func page(_ body: String) -> String {
        "data:text/html," + "<meta name=viewport content='width=device-width'><body style='font:24px system-ui;padding:90px 24px'>\(body)".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    }

    /// The button you can see: some have a twin that's nowhere on the screen.
    private func seen(_ label: String) -> XCUIElement {
        let screen = app.windows.firstMatch.frame
        return app.buttons.matching(identifier: label).allElementsBoundByIndex.last { $0.frame.width > 1 && screen.contains($0.frame) } ?? app.buttons["not on the screen: " + label]
    }

    private func openSearch() {
        app.buttons["search"].firstMatch.tap()
        wait(app.textFields["address"])
        settle(0.6)
    }

    // MARK: actions

    func testSavingCopyingAndNewTabs() throws {
        try begin()
        expect(["done"], "saving a page") { app.buttons["save-page"].firstMatch.tap() }
        expect(["snap"], "undoing it") { app.buttons["Undo"].tap() }
        openSearch()
        expect(["snap"], "copying the link") { app.buttons["Copy Link"].firstMatch.tap() }
        openTabs()
        app.buttons["New tab"].firstMatch.tap()
        wait(app.textFields["address"])
        expect([], "typing") { app.textFields["address"].typeText("delta.example.com") }
        expect(["snap"], "opening a new tab", after: 2) { app.textFields["address"].typeText("\n") }
        openTabs()
        expect(["heavy"], "clearing Today") { clearToday() }
        expect(["snap"], "undoing that") { app.buttons["Undo"].tap() }
    }

    func testSyncByHand() throws {
        try begin(open: [])
        openTabs()
        seen("Settings").tap()
        until("no Sync Now") { self.seen("Sync Now").exists }
        settle()
        expect(["done"], "a sync that works", after: 3) { seen("Sync Now").tap() }
        try FileManager.default.removeItem(at: folder.appending(path: "devices"))
        try Data().write(to: folder.appending(path: "devices"))
        expect(["failed"], "a sync that fails", after: 3) { seen("Sync Now").tap() }
        // Valerie tries again 15 seconds later, without telling your hand.
        expect([], "its own next try", after: 18) {}
    }

    func testFindOnPage() throws {
        try begin(open: [page("<p>one fish</p><p>two fish</p><p>red fish</p>")])
        wait(app.webViews.staticTexts["one fish"], 20)
        openSearch()
        app.buttons["Find"].firstMatch.tap()
        let field = app.searchFields.firstMatch
        wait(field)
        settle()
        expect([], "typing what to find", after: 1.5) { field.typeText("fish") }
        let next = app.buttons["find.nextButton"].exists ? app.buttons["find.nextButton"] : app.buttons["Next"].firstMatch
        if !next.exists { print(app.debugDescription) }
        wait(next)
        expect(["snap"], "the next match") { next.tap() }
        expect(["snap"], "the one after") { next.tap() }
        expect(["edge"], "around to the first") { next.tap() }
        expect(["edge"], "finding nothing", after: 1.5) { field.typeText("zz") }
    }

    func testDownload() throws {
        try begin(open: [page("<a download='note.txt' href='data:application/octet-stream,hello'>Get the file</a>")])
        let link = app.webViews.links["Get the file"]
        wait(link, 20)
        expect(["done"], "a download that finishes", after: 4) { link.tap() }
    }

    /// Without the microphone there's nothing to listen with, and that's said once.
    func testVoiceWithoutPermission() throws {
        app = XCUIApplication()
        app.resetAuthorizationStatus(for: .microphone)
        try begin(open: [], space: "Mobile")
        app.buttons["Search or go to a site"].firstMatch.tap()
        wait(app.buttons["Search by voice"])
        app.buttons["Search by voice"].firstMatch.tap()
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let got = feel(2) {
            for _ in 0..<2 {
                let no = board.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Don'")).firstMatch
                if no.waitForExistence(timeout: 6) { no.tap() }
            }
        }
        XCTAssertEqual(got, ["failed"])
    }

    // MARK: swipes

    func testSpaces() throws {
        try begin()
        // Mobile, Personal, Work: one tick where letting go changes space, also when you go back and forth over it.
        expect([], "a short swipe") { alongBar(60) }
        expect(["threshold"], "to the last space") { alongBar(130) }
        expect(["edge"], "past the last space") { alongBar(130) }
        expect(["threshold"], "back again") { alongBar(-130) }
        expect(["threshold"], "a flick") { alongBar(70, speed: 2500, hold: 0) }
        expect(["edge"], "a flick at the end") { alongBar(70, speed: 2500, hold: 0) }
    }

    func testTabList() throws {
        try begin()
        guard !wide, !sidebarShown else { throw XCTSkip("this shape has a sidebar") }
        expect([], "a small pull") { offBar(40) }
        expect(["threshold"], "pulling the tabs out") { offBar(upright ? 260 : 320) }
        check(sheetOpen, "the list isn’t open")
        let list = app.collectionViews.firstMatch
        if !upright {
            expect(["threshold"], "pulling the list down") { drag(list.at(0.5, 0.1), list.at(0.5, 0.1).withOffset(CGVector(dx: 0, dy: 330)), speed: 400, hold: 0.2) }
            check(!sheetOpen, "the list is still open")
        }
    }

    func testRows() throws {
        try begin()
        openTabs()
        let list = app.collectionViews.firstMatch.frame, w = list.width
        // A row's button is only as wide as its title, so the finger goes down near the list's side.
        func swipe(_ name: String, _ by: CGFloat) {
            let a = point(by < 0 ? list.maxX - 70 : list.minX + 50, row(name).frame.midY)
            drag(a, a.withOffset(CGVector(dx: by, dy: 0)), speed: 400, hold: 0.2)
        }
        expect([], "a short swipe on a tab") { swipe("alpha", -70) }
        expect(["snap"], "its Close button") { app.buttons["swipe-close"].firstMatch.tap() }
        // The sheet keeps its height for a moment after a tab closes, and then the rows move down.
        settle(1.5)
        expect(["threshold"], "a long swipe that closes") { swipe("bravo", -w * 0.65) }
        check(!row("bravo").exists, "bravo is still open")
        settle(1.5)
        expect(["threshold", "done"], "a long swipe that keeps") { swipe("charlie", w * 0.65) }
    }

    func testBackAndForward() throws {
        try begin(open: [page("<a href='data:text/html,<meta name=viewport content=width=device-width><h1>second'>A link</a>")])
        guard !wide else { throw XCTSkip("the sidebar shares the edge") }
        let link = app.webViews.links["A link"], w = app.windows.firstMatch.frame.width, y = app.windows.firstMatch.frame.midY
        wait(link, 20)
        expect(["edge"], "back from the first page") { drag(point(1, y), point(w * 0.6, y), speed: 500, hold: 0.2) }
        openSearch()
        app.textFields["address"].typeText("example.com\n")
        until("the second page never came", 30) { !link.exists && self.app.webViews.staticTexts.count > 0 }
        settle(1.5)
        expect([], "a short swipe back") { drag(point(1, y), point(w * 0.25, y), speed: 250, hold: 0.5) }
        expect(["threshold"], "a long swipe back", after: 1.5) { drag(point(1, y), point(w * 0.8, y), speed: 2500, hold: 0) }
        until("it didn’t go back", 15) { link.exists }
        if !upright { expect(["threshold"], "forward with a flick", after: 1.5) { drag(point(w - 1, y), point(w * 0.4, y), speed: 2500, hold: 0) } }
    }

    // MARK: dragging

    func testReordering() throws {
        try begin()
        openTabs()
        let alpha = row("alpha"), charlie = row("charlie")
        wait(charlie)
        let got = feel { carry(alpha, to: charlie.at(0.5, 0.9)) }
        print("FELT reordering: \(got)")
        XCTAssertEqual(got.first, "lift")
        XCTAssertEqual(got.last, "drop")
        let passed = ["bravo", "charlie"].filter { row($0).frame.midY < row("alpha").frame.midY }
        check(!passed.isEmpty, "it didn’t move")
        // A finger can pass a row between two looks of the system, so one can be missing.
        XCTAssertTrue((1...max(1, passed.count)).contains(got.count - 2) && got.dropFirst().dropLast().allSatisfy { $0 == "snap" }, "one for each row it passed: \(passed), \(got)")
    }

    func testTiles() throws {
        try begin(open: [], space: "Mobile")
        let tiles = app.buttons.matching(identifier: "tile")
        until("no tiles", 20) { tiles.count > 3 }
        let got = feel { carry(tiles.element(boundBy: 0), to: tiles.element(boundBy: 2).middle) }
        print("FELT moving a tile: \(got)")
        XCTAssertEqual([got.first, got.last], ["lift", "drop"])
        XCTAssertTrue((1...2).contains(got.count - 2) && got.dropFirst().dropLast().allSatisfy { $0 == "snap" }, "one for each place it passed: \(got)")
    }

    func testIntoAFolder() throws {
        try begin()
        openTabs()
        wait(app.buttons["Trips"].firstMatch)
        // The system's drag service starts at a simulator's first drag, too late for that one.
        carry(row("bravo"), to: row("charlie").at(0.5, 0.9))
        settle(2)
        let quick = feel(2) { carry(row("alpha"), to: app.buttons["Trips"].firstMatch.middle, hold: 0.4) }
        print("FELT into a folder: \(quick)")
        check(!row("alpha").exists, "alpha isn’t in the folder")
        XCTAssertEqual([quick.first, quick.last], ["lift", "drop"])
        XCTAssertTrue(quick.dropFirst().dropLast().allSatisfy { $0 == "snap" } && quick.count > 2, "\(quick)")
    }

    /// With nothing pinned or saved, a drag offers places for that. They take the room of what's there, so that nothing moves away
    /// from under your finger: a quick drop on the first folder goes into it.
    func testPlacesToDrop() throws {
        try begin()
        openTabs()
        let trips = app.buttons["Trips"].firstMatch
        wait(trips)
        carry(row("bravo"), to: row("charlie").at(0.5, 0.9))
        settle(1.5)
        shot("before-drag")
        shotSoon("during-drag")
        carry(row("charlie"), to: row("alpha").at(0.5, 0.5), hold: 5)
        settle(1.5)
        // iOS can call a drag off that's over before it began: then the tab is where it was, and never at a place on the way.
        for _ in 0..<5 where row("charlie").exists {
            drag(row("charlie").middle, trips.middle, press: 0.6, speed: 900, hold: 0.1)
            settle(1.5)
            check(!row("charlie").exists || row("charlie").frame.midY > todayLine.frame.midY, "charlie landed at a place on the way")
        }
        check(!row("charlie").exists, "charlie isn’t in the folder")
        let top = sidebarShown ? app.buttons["search-sidebar"].firstMatch.middle : app.descendants(matching: .any)["space-title"].firstMatch.middle
        carry(row("alpha"), to: top)
        settle()
        shot("now-pinned")
        check(row("alpha").frame.midY < trips.frame.midY && row("alpha").frame.width < 150, "alpha isn’t a tile: \(row("alpha").frame)")

        try begin(space: "Work")
        openTabs()
        wait(row("charlie"))
        shot("before-drag-empty")
        shotSoon("during-drag-empty")
        carry(row("charlie"), to: row("bravo").middle, hold: 5)
        settle(1.5)
        carry(row("alpha"), to: todayLine.middle)
        settle()
        shot("kept")
        check(row("alpha").frame.midY < todayLine.frame.midY, "alpha isn’t kept")
    }

    func testOntoASpace() throws {
        try begin()
        openTabs()
        let work = app.buttons["Work"].firstMatch
        let got = feel { carry(row("alpha"), to: work.middle, hold: 0.2) }
        print("FELT onto a space: \(got)")
        XCTAssertEqual([got.first, got.last], ["lift", "drop"])
        XCTAssertEqual(got.filter { $0 == "drop" }.count, 1)
    }

    // MARK: levels

    func testLight() throws {
        try begin("light")
        openSearch()
        expect([], "copying is silent") { app.buttons["Copy Link"].firstMatch.tap() }
        expect(["done"], "saving isn’t") { app.buttons["save-page"].firstMatch.tap() }
        expect(["threshold"], "nor the point of a swipe") { alongBar(130) }
        expect([], "but its end is") { alongBar(130) }
        alongBar(-130)
        openTabs()
        expect([], "and so is closing today’s tabs") { clearToday() }
    }

    func testOff() throws {
        try begin("false")
        app.buttons["save-page"].firstMatch.tap()
        alongBar(130)
        alongBar(130)
        alongBar(-130)
        openTabs()
        clearToday()
        settle()
        XCTAssertEqual(felt, [])
    }
}
