import XCTest

/// Dragging and sliding with a (pretend) finger. Each test runs in whatever shape the device has: a sheet on a phone, a
/// sidebar on an iPad or an open Duo.
@MainActor final class TouchTests: Walk {
    private let tabs = ["https://alpha.example.com/", "https://bravo.example.com/", "https://charlie.example.com/"]

    private func start(_ profile: String, open: [String]? = nil, undoStays: Int? = nil, atTheSide: Bool = false) throws {
        try launch(profile, open: open ?? tabs, undoStays: undoStays, settings: withTiles, atTheSide: atTheSide)
        if !atTheSide { stand(wide: false) }
        settle(1.5)
        openTabs()
        wait(app.buttons["Wikipedia"])
        settle(0.8)
    }

    /// Going to a tab closes the list, every time: it once stayed open for good after a few taps.
    func testGoingToTabs() throws {
        try start("going")
        for i in 0..<12 {
            openTabs()
            row(i % 2 == 0 ? "Swift" : "bravo").tap()
            until("the list stayed open (tap \(i + 1))", 3) { !self.sheetOpen }
        }
    }

    func testReorderTabs() throws {
        try start("reorder")
        let alpha = row("alpha"), charlie = row("charlie")
        reveal("charlie")
        shot("reorder")
        XCTAssertLessThan(alpha.frame.minY, charlie.frame.minY)
        // On a low list the last row is partly under the row of spaces.
        let end = app.collectionViews.firstMatch.frame.maxY
        carry(alpha, to: charlie.at(0.5, 0).withOffset(CGVector(dx: 0, dy: min(charlie.frame.height * 0.95, end - charlie.frame.minY - 6))))
        until("alpha didn’t move below charlie") { alpha.frame.minY > charlie.frame.minY }
        shot("reordered")
    }

    func testMoveWithoutDragging() throws {
        try start("menu")
        let alpha = row("alpha"), bravo = row("bravo")
        bravo.press(forDuration: 1)
        app.buttons["Move to…"].tap()
        app.buttons["One Up"].tap()
        until("One Up didn’t move it") { bravo.frame.minY < alpha.frame.minY }
        settle()
        check(sidebarShown || sheetOpen, "using a tab’s menu closed the list")
    }

    /// Closing a kept tab leaves it in the list and in what the Mac gets; only the action that says so removes it.
    func testClosingKeepsSavedTabs() throws {
        try start("close")
        let swift = row("Swift")
        swift.tap()
        settle(2.5)
        openTabs()
        swift.swipeLeft(velocity: .slow)
        settle()
        let close = app.collectionViews.buttons.matching(NSPredicate(format: "label == 'Close'")).firstMatch
        if close.exists { close.tap() }
        settle()
        check(swift.exists, "closing took a kept tab out of the list")
        shot("closed-kept")
        swift.press(forDuration: 1)
        wait(app.buttons["Close and Remove from Sidebar"])
        check(!app.buttons["Close Tab"].exists, "a closed tab still offers to close")
        shot("kept-menu")
        app.buttons["Close and Remove from Sidebar"].tap()
        until("the tab is still there") { !swift.exists }
        until("the list that went up isn’t right", 30) {
            guard let f = self.phoneFiles.first, let text = try? String(contentsOf: f, encoding: .utf8) else { return false }
            return !text.contains("swift.org") && text.contains("github.com") && text.contains("Trips")
        }
        app.buttons["Trips"].firstMatch.press(forDuration: 1)
        wait(app.buttons["Delete Folder (keep tabs)"])
        shot("folder-menu")
        app.buttons["Delete Folder (keep tabs)"].tap()
        until("the folder’s tabs are gone") { !self.app.buttons["Trips"].exists && self.app.buttons["Kyoto"].exists }
    }

    func testReorderTiles() throws {
        try start("tiles")
        let wikipedia = app.buttons["Wikipedia"], github = app.buttons["GitHub"]
        XCTAssertLessThan(github.frame.minX, wikipedia.frame.minX)
        carry(wikipedia, to: github.at(0.1, 0.5))
        until("the tiles didn’t trade places") { wikipedia.frame.minX < github.frame.minX }
    }

    func testPinAndKeepByDragging() throws {
        try start("pin")
        carry(row("bravo"), to: app.buttons["MDN"].at(0.2, 0.5))
        until("bravo isn’t a tile") { abs(self.row("bravo").frame.width - self.app.buttons["GitHub"].frame.width) < 2 }
        carry(row("charlie"), to: app.buttons["Swift"].at(0.5, 0.05))
        until("charlie isn’t kept") { self.row("charlie").frame.maxY <= self.app.buttons["Swift"].frame.minY + 2 }
        shot("pinned")
    }

    /// With tiles that don't fill their row, the room beside the last one pins too, next to it and at the end of the row. Work has two tiles.
    func testPinInTheRoomBesideTheTiles() throws {
        for (profile, x) in [("beside", 1.6), ("rowend", 2.7)] {
            try launch(profile, open: tabs, space: "Work", mobile: "fill_tile_rows: false")
            settle(1.5)
            openTabs()
            let last = app.buttons["crates.io"], bravo = row("bravo")
            wait(last)
            wait(bravo)
            settle(0.8)
            carry(bravo, to: last.at(x, 0.5))
            until("bravo isn’t a tile after the last one (\(profile))") { abs(bravo.frame.midY - last.frame.midY) < 2 && bravo.frame.minX > last.frame.maxX && abs(bravo.frame.width - last.frame.width) < 2 }
            shot("pinned-\(profile)")
            // A tile that's dropped there goes to the end and stays pinned.
            let first = app.buttons["Rust"]
            carry(first, to: bravo.at(1.6, 0.5))
            until("the first tile isn’t the last (\(profile))") { abs(first.frame.midY - last.frame.midY) < 2 && first.frame.minX > bravo.frame.maxX }
            // And the tile that's first now.
            carry(last, to: first.at(1.6, 0.5))
            until("crates.io isn’t the last (\(profile))") { abs(last.frame.midY - first.frame.midY) < 2 && last.frame.minX > first.frame.maxX }
        }
    }

    /// Until its menu opens, moving a tab that you hold is a drag, also towards where the menu would be. Not to the end of the tiles, where Pin
    /// in the menu would put it too.
    func testHoldingLongerStillDrags() throws {
        for press in [0.6, 0.8, 1] {
            try launch("longer\(press)", open: tabs, space: "Work")
            settle(1.5)
            openTabs()
            let rust = app.buttons["Rust"], bravo = row("bravo")
            wait(rust)
            wait(bravo)
            settle(0.8)
            drag(bravo.middle, rust.at(0.1, 0.5), press: press, speed: 260, hold: 0.4)
            until("bravo isn’t the first tile after \(press) s") { abs(bravo.frame.midY - rust.frame.midY) < 2 && bravo.frame.minX < rust.frame.minX }
            let alpha = row("alpha")
            drag(rust.middle, alpha.middle, press: press, speed: 260, hold: 0.4)
            until("Rust isn’t among the open tabs after \(press) s") { rust.frame.minY > self.todayLine.frame.minY }
        }
    }

    /// Held and let go: the menu, and the tab doesn't open. A tile has it too.
    func testLettingGoOpensTheMenu() throws {
        try start("letgo")
        for (n, held) in [row("bravo"), app.buttons["GitHub"]].enumerated() {
            for press in [0.6, 1.5] {
                held.press(forDuration: press)
                wait(app.buttons["Copy Link"], 5)
                shot("let-go-\(n)-\(press)")
                app.buttons["Copy Link"].tap()
                until("the menu is still there") { !self.app.buttons["Copy Link"].exists }
                settle()
                check(sidebarShown || sheetOpen, "holding a tab went to it")
            }
        }
        // A quick tap still goes to the tab.
        row("bravo").tap()
        if !wide { until("the list is still open") { !self.sheetOpen } }
    }

    /// Held still, the menu opens while the finger is down. One at a time, and a tap elsewhere closes it.
    func testHoldingStillOpensTheMenu() throws {
        try start("still")
        for (n, held) in [row("bravo"), app.buttons["GitHub"]].enumerated() {
            let was = held.frame, copy = app.buttons.matching(identifier: "Copy Link")
            shotSoon("still-\(n)")
            drag(held.middle, held.middle.withOffset(CGVector(dx: 1, dy: 2)), press: 1, speed: 100, hold: 4)
            wait(copy.firstMatch, 5)
            shot("still-\(n)-let-go")
            check(copy.count == 1, "\(copy.count) menus")
            let w = app.windows.firstMatch.frame
            point(w.width * 0.4, w.height * 0.08).tap()
            until("the menu stays") { copy.count == 0 }
            settle()
            openTabs()
            check(held.exists && abs(held.frame.midY - was.midY) < 3, "it was dragged after its menu opened")
        }
    }

    /// Two quick taps on a tab: you stay where you were, with its menu open.
    func testTwoTapsOpenTheMenu() throws {
        try start("two-taps")
        for name in ["bravo", "charlie"] {
            reveal(name)
            row(name).doubleTap()
            wait(app.buttons["Copy Link"], 5)
            shot("two-taps-" + name)
            check(app.buttons["Share…"].exists && app.buttons["Pin"].exists, "the menu isn’t \(name)’s")
            check(sidebarShown || sheetOpen, "the list is gone")
            app.buttons["Copy Link"].tap()
            settle()
            check(sidebarShown || sheetOpen, "the list went after the menu")
        }
        row("bravo").doubleTap()
        wait(app.buttons["Share…"], 5)
        app.buttons["Share…"].tap()
        settle(2.5)
        shot("share-sheet")
    }

    /// Taking a kept tab or a whole folder out can be undone. Undo stays longer here: on iOS 27 the test tool waits a minute
    /// around each menu.
    func testUndoRemoving() throws {
        try start("undo", undoStays: 150)
        for (name, action) in [("Swift", "Close and Remove from Sidebar"), ("Trips", "Delete Folder and Its Tabs")] {
            let y = row(name).frame.minY
            row(name).press(forDuration: 1)
            wait(app.buttons[action])
            app.buttons[action].tap()
            wait(app.staticTexts["No longer saved, on any device"], 3)
            check(!row(name).exists, "\(name) is still there")
            shot("undo-\(name)")
            app.buttons["Undo"].tap()
            until("Undo didn’t bring \(name) back") { self.row(name).exists && abs(self.row(name).frame.minY - y) < 2 }
        }
        row("Trips").tap()
        wait(row("Kyoto"))
    }

    /// Putting a kept tab in Today says what that means, and can be undone.
    func testDraggingOutOfKeptTabs() throws {
        try start("unsave", undoStays: 60)
        let swift = row("Swift"), alpha = row("alpha")
        carry(swift, to: alpha.at(0.5, 0.9))
        until("Swift didn’t go to Today") { swift.frame.minY > alpha.frame.minY - 2 }
        wait(app.staticTexts["No longer saved, on any device"], 3)
        shot("no-longer-saved")
        app.buttons["Undo"].tap()
        until("Undo didn’t bring it back") { swift.frame.minY < alpha.frame.minY }
    }

    func testIntoFolder() throws {
        try start("folder")
        // Straight onto a closed folder.
        carry(row("alpha"), to: app.buttons["Trips"].middle, hold: 0.5)
        until("alpha is still in Today") { !self.row("alpha").exists }
        // Waiting over it opens it.
        carry(row("bravo"), to: app.buttons["Trips"].middle, hold: 2.2)
        until("the folder didn’t open") { self.app.buttons["Kyoto"].exists && self.row("alpha").exists }
        until("bravo isn’t in the folder") { self.row("bravo").frame.minY < self.app.buttons["Swift"].frame.minY }
        shot("folder")
        // Out again. On a low screen, Today has to be scrolled into view first.
        if !row("charlie").exists { app.collectionViews.firstMatch.swipeUp(velocity: .slow); settle(0.8) }
        carry(row("alpha"), to: row("charlie").at(0.5, 0.05))
        until("alpha didn’t leave the folder") { self.row("alpha").frame.minY > self.app.buttons["Swift"].frame.minY }
    }

    /// After any drag, however it ended: a swipe changes space, the next drag works, and a swipe closes a tab.
    private func checkNothingIsStuck(_ after: String, closing last: String = "charlie") {
        openTabs()
        if currentSpace != "Personal" { app.buttons["Personal"].firstMatch.tap(); settle() }
        reveal(last)
        wait(row(last))
        settle(1.5)
        shot("after-" + after)
        // Something held over the folder on its way has opened it, which leaves no room for the tabs on a low screen.
        if app.buttons["Kyoto"].exists { row("Trips").tap(); settle() }
        // Each space's list has its own height.
        // A busy simulator can lose a quick swipe; an app that is stuck takes none of them.
        func slide(_ by: CGFloat, to space: String) {
            for _ in 0..<3 where currentSpace != space {
                let l = todayLine.frame
                drag(point(l.midX - by / 2, l.midY), point(l.midX + by / 2, l.midY), speed: 900, hold: 0)
                settle(1.5)
            }
            check(currentSpace == space, "\(after): a swipe doesn’t go to \(space)")
        }
        slide(-120, to: "Work")
        slide(120, to: "Personal")
        for name in ["alpha", "bravo"] { reveal(name) }
        let first = row("alpha").frame.minY < row("bravo").frame.minY
        carry(row("bravo"), to: row("alpha").at(0.5, first ? 0.05 : 0.95))
        until("\(after): the next drag does nothing", 4) { (self.row("alpha").frame.minY < self.row("bravo").frame.minY) != first }
        settle()
        reveal(last)
        let list = app.collectionViews.firstMatch.frame, y = row(last).frame.midY
        drag(point(list.maxX - 70, y), point(list.maxX - 70 - list.width * 0.65, y), speed: 400, hold: 0.2)
        until("\(after): a swipe doesn’t close a tab", 4) { !self.row(last).exists }
        settle()
    }

    private var screen: CGRect { app.windows.firstMatch.frame }
    private func place(_ name: String) -> CGPoint { let f = app.buttons[name].firstMatch.frame; return CGPoint(x: f.midX, y: f.midY) }
    private func middle(_ e: XCUIElement) -> CGPoint { CGPoint(x: e.frame.midX, y: e.frame.midY) }

    /// A busy simulator can miss that something was picked up.
    private func carryUntil(_ done: () -> Bool, _ path: [(CGPoint, Double)]) {
        for _ in 0..<3 where !done() {
            // First a little way, as a finger does: a quick start can count as scrolling.
            let (p, t) = path[1]
            fingers([path.prefix(2) + [(CGPoint(x: p.x, y: p.y + 14), t + 0.2)] + path.dropFirst(2)])
            settle(2)
        }
    }

    /// You carry something to another space and let go where nothing takes it: the place it came from is gone by then.
    func testLettingGoInAnotherSpace() throws {
        try start("stray")
        try needsTouchPaths()
        // The settings button takes no drops, and it stays where it is when the list gets another height.
        let work = place("Work"), nowhere = CGPoint(x: todayLine.frame.minX + 14, y: work.y), personal = place("Personal"), a = middle(row("alpha"))
        carryUntil({ self.currentSpace == "Work" }, [(a, 0), (a, 0.75), (work, 1.7), (work, 3.3), (nowhere, 3.9), (nowhere, 4.3)])
        shot("stray-tab")
        check(currentSpace == "Work", "it didn’t go to Work")
        checkNothingIsStuck("tab")
        // A tile of the start page, held over the controls until the list is there.
        if sheetOpen { app.buttons["close-tabs"].firstMatch.tap(); settle() }
        try launch("stray", fresh: false, space: "Mobile")
        settle(2.5)
        let tile = middle(app.buttons.matching(identifier: "tile").element(boundBy: 0))
        var way = [(tile, 0.0), (tile, 0.75)]
        if !sidebarShown { let t = place("tabs"); way += [(t, 1.5), (t, 3)] }
        let t = way.last!.1
        carryUntil({ self.currentSpace == "Personal" }, way + [(personal, t + 0.8), (personal, t + 2.4), (nowhere, t + 3), (nowhere, t + 3.4)])
        shot("stray-tile")
        check(currentSpace == "Personal", "it didn’t go to Personal")
        checkNothingIsStuck("tile", closing: "bravo")
    }

    /// Work has no page open: a tab that you carry there and drop on its start page opens in Work.
    func testOntoAnotherSpacesStartPage() throws {
        try start("startpage")
        try needsTouchPaths()
        let work = place("Work"), a = middle(row("alpha")), page = CGPoint(x: screen.midX, y: 90)
        carryUntil({ !self.sheetOpen }, [(a, 0), (a, 0.75), (work, 1.7), (work, 3.3), (page, 3.9), (page, 4.5)])
        shot("start-page")
        check(currentSpace == "Work", "it went back to \(currentSpace)")
        openTabs()
        check(row("alpha").exists && row("alpha").frame.midY > todayLine.frame.midY, "alpha isn’t in Work’s Today")
    }

    /// A call, or another app, while you carry a tab.
    func testAnotherAppInMidDrag() throws {
        try start("call")
        try needsTouchPaths()
        let a = middle(row("alpha")), b = middle(row("charlie"))
        try callSoon()
        fingers([[(a, 0), (a, 0.75), (b, 1.6), (b, 6)]])
        check(XCUIApplication(bundleIdentifier: "com.apple.Preferences").wait(for: .runningForeground, timeout: 10), "no other app came")
        app.activate()
        settle(2)
        checkNothingIsStuck("call")
    }

    /// A call, or another app, while you push the divider between two pages: they go back to where they were, and the next push works.
    func testAnotherAppWhileYouPushTheDivider() throws {
        try start("push")
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("no room for two pages, or no touch paths there") }
        let divider = app.descendants(matching: .any)["divider"].firstMatch
        // A busy simulator can miss that something was picked up.
        for _ in 0..<3 where !divider.exists {
            carry(row("bravo"), to: point(screen.width * 0.2, screen.height * 0.22), hold: 0.5)
            settle(3)
        }
        until("no second page") { divider.exists && !self.sheetOpen }
        let half = divider.frame.midX
        drag(divider.middle, point(half + screen.width * 0.1, divider.frame.midY), speed: 300, hold: 0.2)
        until("the divider didn’t move") { divider.frame.midX > half + 40 }
        settle()
        let a = middle(divider), b = CGPoint(x: a.x - screen.width * 0.25, y: a.y)
        try callSoon()
        fingers([[(a, 0), (a, 0.1), (b, 0.9), (b, 6)]])
        check(XCUIApplication(bundleIdentifier: "com.apple.Preferences").wait(for: .runningForeground, timeout: 10), "no other app came")
        app.activate()
        settle(2)
        shot("divider-back")
        check(abs(divider.frame.midX - a.x) < 3, "the pages stayed where the finger left them: \(divider.frame.midX), not \(a.x)")
        drag(divider.middle, point(b.x, b.y), speed: 300, hold: 0.2)
        until("the next push starts from the wrong place") { abs(divider.frame.midX - b.x) < 30 }
    }

    func testToAnotherSpace() throws {
        try start("space")
        carry(row("alpha"), to: app.buttons["Work"].firstMatch.middle, hold: 0.2)
        until("alpha is still here") { !self.row("alpha").exists }
        // A slow simulator can count the drop as waiting, which goes to Work.
        if !row("bravo").exists { app.buttons["Personal"].firstMatch.tap(); wait(row("bravo")); settle(0.6) }
        // Waiting over a space's icon goes there, and the tab can be put down in its list.
        let spot = app.buttons["Work"].firstMatch.middle
        carry(row("bravo"), to: spot, hold: 1.6)
        // By place: on a closed iPhone Duo nothing in a list counts as hittable, though taps and drags work.
        let shown = { (b: XCUIElement) in b.exists && self.app.windows.firstMatch.frame.contains(b.frame) }
        until("Work didn’t open") { shown(self.app.buttons["crates.io"]) }
        until("the tabs aren’t in Work") { shown(self.row("alpha")) && shown(self.row("bravo")) }
        settle(0.8)
        shot("moved-space")
        // The drag is over: a tab takes swipes again.
        drag(row("bravo").at(0.6, 0.5), row("bravo").at(0.4, 0.5), speed: 300)
        until("a swipe on the moved tab does nothing") { self.app.buttons["swipe-close"].firstMatch.exists }
    }

    /// Held at the side of the list, a tab goes on to the next space, and you put it down in the list there.
    func testCarryingToTheSideChangesSpace() throws {
        try start("side")
        try needsTouchPaths()
        let list = app.collectionViews.firstMatch.frame.intersection(screen), a = middle(row("alpha")), side = CGPoint(x: list.maxX - 8, y: a.y)
        carryUntil({ self.currentSpace != "Personal" }, [(a, 0), (a, 0.75), (side, 1.5), (side, 2.4), (CGPoint(x: list.midX, y: a.y), 2.8), (CGPoint(x: list.midX, y: a.y), 3.4)])
        shot("side")
        check(currentSpace == "Work", "it went to \(currentSpace)")
        until("alpha isn’t in Work") { self.row("alpha").exists && self.app.windows.firstMatch.frame.contains(self.row("alpha").frame) }
        // The drag is over: a tab takes swipes again.
        settle(0.8)
        drag(row("alpha").at(0.6, 0.5), row("alpha").at(0.4, 0.5), speed: 300)
        until("a swipe on the moved tab does nothing") { self.app.buttons["swipe-close"].firstMatch.exists }
    }

    /// Carried up or down by its icon, near the side, a tab stays in its space.
    func testCarryingAlongTheSideStaysInTheSpace() throws {
        try start("along")
        try needsTouchPaths()
        let list = app.collectionViews.firstMatch.frame.intersection(screen), x = list.minX + 26, a = row("alpha").frame.midY, c = row("charlie").frame
        carryUntil({ self.row("alpha").frame.minY > self.row("bravo").frame.minY }, [(CGPoint(x: x, y: a), 0), (CGPoint(x: x, y: a), 0.75), (CGPoint(x: x, y: c.midY + 8), 1.6), (CGPoint(x: x, y: c.midY + 8), 3.4)])
        check(currentSpace == "Personal", "it went to \(currentSpace)")
        check(row("alpha").frame.minY > row("bravo").frame.minY, "alpha didn’t move down")
    }

    func testReorderSpaces() throws {
        try start("spaces")
        let personal = app.buttons["Personal"].firstMatch, work = app.buttons["Work"].firstMatch
        // One above the other in an iPhone Duo's strip, side by side everywhere else.
        func first() -> Bool { let a = personal.frame, b = work.frame; return abs(a.minX - b.minX) > 4 ? a.minX < b.minX : a.minY < b.minY }
        let before = first()
        carry(work, to: personal.middle, hold: 0.4)
        until("the spaces didn’t trade places") { first() != before }
    }

    /// Scrolling and quick swipes must never pick a tab up, and a drag must never close the sheet.
    func testScrollingIsNotDragging() throws {
        try start("scroll", open: (1...24).map { "https://site\($0).example.com/" })
        // An open iPhone Duo on its side shows three rows.
        let a = row("site2."), b = row(row("site4.").exists ? "site4." : "site3.")
        let first = b.frame.minY
        drag(a.middle, a.at(0.5, -0.8), speed: 900)
        settle()
        check(!b.exists || abs(b.frame.minY - first) > 20, "the list didn’t scroll")
        drag(a.at(0.5, -0.8), a.at(0.5, 2), speed: 900)
        settle()
        check(a.frame.minY < b.frame.minY, "scrolling moved a tab")
        if sheetOpen {
            carry(b, to: a.at(0.5, 0.1))
            check(sheetOpen, "a drag closed the sheet")
        }
        shot("scrolled-list")
    }

    func testSheetFollowsTheFinger() throws {
        try launch("sheet", open: tabs)
        settle(1.5)
        guard !wide, !sidebarShown else { throw XCTSkip("this shape has a sidebar") }
        let upright = bar.frame.height > bar.frame.width, b = bar.at(0.5, 0.5)
        check(app.buttons["tabs"].isHittable, "something covers the bar")
        func pull(_ by: CGFloat, hold: Double) { drag(b, b.withOffset(upright ? CGVector(dx: -by, dy: 0) : CGVector(dx: 0, dy: -by)), speed: 300, hold: hold) }
        pull(40, hold: 0.6)
        settle(0.6)
        check(!sheetOpen, "a small pull that stops should close again")
        pull(upright ? 260 : 300, hold: 0.4)
        until("a long pull didn’t open the sheet") { self.sheetOpen }
        check(!app.textFields["address"].exists, "the pull also pressed a button")
        app.buttons["close-tabs"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.1)).tap()
        until("a tap outside didn’t close the sheet") { !self.sheetOpen }
        // A flick is enough.
        drag(b, b.withOffset(upright ? CGVector(dx: -90, dy: 0) : CGVector(dx: 0, dy: -90)), speed: 1800, hold: 0)
        until("a flick didn’t open the sheet") { self.sheetOpen }
    }

    func testSwipingTheBarChangesSpace() throws {
        try launch("barswipe", open: tabs)
        settle(1.5)
        if sidebarShown { toggle.tap(); settle() }
        let upright = bar.frame.height > bar.frame.width, before = currentSpace
        // In a strip, up and down on the spaces' icons and the gaps around them scrolls the icons, so this starts at a button.
        let from = upright ? app.buttons["search"].firstMatch.middle : bar.at(0.7, 0.5)
        drag(from, upright ? from.withOffset(CGVector(dx: 0, dy: -130)) : bar.at(0.25, 0.5), speed: 900)
        until("the space didn’t change") { self.currentSpace != before }
        if upright {
            settle()
            let on = currentSpace, icons = app.descendants(matching: .any)["strip-spaces"].firstMatch.middle
            drag(icons, icons.withOffset(CGVector(dx: -120, dy: 0)), speed: 900)
            until("sideways on the icons didn’t change the space") { self.currentSpace != on }
        }
        check(!app.textFields["address"].exists, "the swipe also pressed a button")
        // A swipe that comes back changes nothing.
        let now = currentSpace
        let back = upright ? from : bar.middle
        drag(back, upright ? back.withOffset(CGVector(dx: 0, dy: -12)) : bar.at(0.56, 0.5), speed: 200, hold: 0.3)
        settle(0.6)
        XCTAssertEqual(currentSpace, now)
    }

    /// A page with one link that stays where it is, unlike a real site's.
    private let linkPage = "data:text/html," + "<meta name=viewport content='width=device-width'><body style='font:28px system-ui;padding:80px 24px'><a href='https://www.iana.org/help/example-domains'>A link to carry</a>".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!

    func testLinkFromAPageBecomesATab() throws {
        try launch("link", open: [linkPage])
        let link = app.webViews.links.firstMatch
        wait(link, 40)
        settle(2)
        shot("link-page")
        let into = sidebarShown ? app.buttons["New Tab"].at(0.5, 0.95) : app.buttons["tabs"].middle
        drag(link.middle, into, press: 0.9, speed: 260, hold: sidebarShown ? 0.4 : 0.2)
        settle()
        openTabs()
        until("the link didn’t open", 10) { self.row("iana").exists }
        shot("link")
    }

    // MARK: with room for a sidebar

    private func needsTouchPaths() throws { if wide || env["DEVICE"]?.hasPrefix("open") == true { throw XCTSkip("touch paths don’t reach an open iPhone Duo’s inner screen") } }
    private func needsWide() throws { if !wide { throw XCTSkip("this shape has no sidebar") } }

    func testHideAndShowSidebar() throws {
        try start("sidebar", open: ["https://en.wikipedia.org/wiki/Lisbon"], atTheSide: true)
        try needsWide()
        let web = app.webViews.firstMatch
        wait(web.links.firstMatch, 40)
        settle(2)
        let spot = toggle.frame, page = web.frame
        shot("sidebar-shown")

        toggle.tap()
        until("the button didn’t hide the sidebar") { !self.sidebarShown }
        settle(0.8)
        XCTAssertEqual(toggle.frame.midX, spot.midX, accuracy: 1)
        XCTAssertEqual(toggle.frame.midY, spot.midY, accuracy: 1)
        XCTAssertGreaterThan(web.frame.width, page.width + 150)
        check(bar.exists, "the controls should be there")
        shot("sidebar-hidden")

        // Pull it back from the grip at the edge (or from a Duo's controls), then push it away again.
        let right = app.windows.firstMatch.frame.width, y = web.frame.minY + web.frame.height * 0.6, edge = page.maxX
        let from = bar.frame.height > bar.frame.width ? bar.frame.midX : right - 6
        drag(point(from, y), point(from - 70, y), speed: 300, hold: 0.4)
        settle(0.8)
        check(!sidebarShown, "a short pull that stops should go back")
        drag(point(from, y), point(from - 240, y), speed: 500, hold: 0.2)
        until("the pull didn’t show the sidebar") { self.sidebarShown }
        settle(0.8)
        XCTAssertEqual(web.frame.width, page.width, accuracy: 2)
        drag(point(edge - 4, y), point(edge + 220, y), speed: 500, hold: 0.2)
        until("the push didn’t hide the sidebar") { !self.sidebarShown }

        // It stays hidden the next time.
        settle()
        XCUIDevice.shared.press(.home)
        settle(2)
        app.terminate()
        try launch("sidebar", fresh: false, atTheSide: true)
        wait(toggle)
        check(!sidebarShown, "the choice wasn’t kept")
    }

    /// A flick: the system only goes back when the finger is still moving as it lifts.
    private func swipeBack(_ y: CGFloat) { drag(point(0, y), point(240, y), speed: 2500) }

    func testBackSwipe() throws {
        try launch("back", open: [linkPage])
        if wide { throw XCTSkip("the sidebar's own test covers this") }
        let first = app.webViews.links["A link to carry"], second = app.webViews.links["IANA-managed Reserved Domains"]
        wait(first, 40)
        first.tap()
        wait(second, 40)
        settle(2)
        swipeBack(300)
        until("the page didn’t go back", 10) { first.exists }
        check(app.buttons["tabs"].isHittable, "the swipe did something else too")
    }

    /// Again and again: a swipe that only works most of the time is a broken one. Says how each went. Only quick ones, because
    /// in a simulator the system ignores slower made-up swipes, in Safari too.
    func testBackSwipeEveryTime() throws {
        try launch("backmany", open: [linkPage])
        if wide { throw XCTSkip("the sidebar's own test covers this") }
        let first = app.webViews.links["A link to carry"], second = app.webViews.links["IANA-managed Reserved Domains"]
        wait(first, 40)
        var went: [String] = []
        for (n, speed) in [2500.0, 3000, 2500, 3000, 2500, 3000].enumerated() {
            first.tap()
            wait(second, 40)
            // The page before it has to be one to go back to, and gone from the screen.
            until("the link didn’t open", 30) { self.app.buttons["Back"].isEnabled && !first.exists }
            settle(1)
            let from = Date()
            drag(point(0, 300), point(240, 300), speed: XCUIGestureVelocity(speed))
            let swiped = Date(), end = swiped.addingTimeInterval(6)
            while !first.exists, Date() < end { Thread.sleep(forTimeInterval: 0.1) }
            let ok = first.exists
            if !ok { shot("stayed-\(n)"); app.buttons["Back"].tap(); wait(first) }
            went.append("\(Int(speed)): \(ok ? "back" : "stayed"), swipe \(String(format: "%.2f", swiped.timeIntervalSince(from))) s, page after \(String(format: "%.2f", Date().timeIntervalSince(swiped))) s")
            settle(0.5)
        }
        print("BACKSWIPE " + went.joined(separator: " | "))
        XCTAssertEqual(went.filter { $0.contains("stayed") }, [])
    }

    /// With the sidebar hidden, the page keeps its own swipes at both edges; the grip still brings the sidebar.
    func testBackSwipeWithSidebarHidden() throws {
        try launch("backswipe", open: [linkPage], atTheSide: true)
        settle(1.5)
        try needsWide()
        if sidebarShown { toggle.tap(); settle() }
        let first = app.webViews.links["A link to carry"], second = app.webViews.links["IANA-managed Reserved Domains"]
        wait(first, 40)
        first.tap()
        wait(second, 40)
        settle(2)
        let web = app.webViews.firstMatch.frame
        swipeBack(web.minY + web.height * 0.25)
        until("the page didn’t go back", 10) { first.exists }
        check(!sidebarShown, "the sidebar took the page’s back swipe")
        settle()
        // On a Duo the controls are at that edge, and Forward is one of them.
        if bar.frame.height > bar.frame.width { return }
        let y = web.minY + web.height * 0.25
        drag(point(web.maxX - 1, y), point(web.maxX - 260, y), speed: 2500)
        until("the page didn’t go forward", 10) { second.exists }
        check(!sidebarShown, "the sidebar took the page’s forward swipe")
        settle()
        // Nothing to go forward to: the whole edge brings the sidebar.
        drag(point(web.maxX - 1, y), point(web.maxX - 260, y), speed: 500)
        until("the edge didn’t bring the sidebar") { self.sidebarShown }
    }

    /// Showing a kept tab beside the page leaves it kept, as on the computer.
    func testKeptTabBesideThePage() throws {
        try start("beside", open: ["https://example.com/"], atTheSide: true)
        try needsWide()
        wait(app.webViews.firstMatch, 30)
        settle(2)
        let page = app.webViews.firstMatch.frame, divider = app.descendants(matching: .any)["divider"].firstMatch
        carry(row("Swift"), to: point(page.maxX - page.width * 0.2, page.midY), hold: 0.5)
        until("no second page") { divider.exists }
        settle(4)
        shot("beside")
        let text = (try? String(contentsOf: phoneFiles.first ?? URL(fileURLWithPath: "/"), encoding: .utf8)) ?? ""
        check(text.isEmpty || text.contains("swift.org"), "the list that went up lacks the kept tab")
        app.terminate()
        try launch("beside", fresh: false)
        openTabs()
        wait(row("Swift"))
        XCTAssertLessThan(row("Swift").frame.minY, app.buttons["New Tab"].firstMatch.frame.minY)
    }

    func testSplit() throws {
        try start("split", open: ["https://example.com/", "https://en.wikipedia.org/wiki/Lisbon"])
        guard env["DEVICE"]?.hasPrefix("open") == true || UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("no room for two pages") }
        let stage = app.webViews.firstMatch
        wait(stage, 30)
        settle(2)
        let page = stage.frame, divider = app.descendants(matching: .any)["divider"].firstMatch
        // Above the tab list. It goes away when the tab has landed.
        let high = page.minY + page.height * 0.22, right = point(page.maxX - page.width * 0.2, high)
        carry(row("wikipedia.org"), to: right, hold: 0.5)
        until("no second page") { divider.exists && !self.sheetOpen }
        settle(3)
        shot("split")
        let x = divider.frame.midX
        drag(divider.middle, point(x - page.width * 0.15, divider.frame.midY), speed: 300, hold: 0.2)
        until("the divider didn’t move") { divider.frame.midX < x - 30 }
        settle()
        shot("split-narrow")
        // Out by its handle, back into the bar.
        let handle = app.buttons["handle-active"]
        carry(handle, to: bar.middle, hold: 0.1)
        until("the split is still there") { !divider.exists }
        if sheetOpen { app.buttons["close-tabs"].firstMatch.at(0.3, 0.1).tap() }
        settle()

        // And once more, ended by pushing the divider all the way over.
        openTabs()
        carry(row("Wikipedia, the").exists ? row("Wikipedia, the") : row("Lisbon"), to: point(page.minX + page.width * 0.2, high), hold: 0.5)
        until("no second page on the other side") { divider.exists }
        settle(0.6)
        drag(divider.middle, point(page.maxX - 10, divider.frame.midY), speed: 700, hold: 0.1)
        until("pushing the divider over didn’t end the split") { !divider.exists }
    }
}
