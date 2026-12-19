import XCTest

/// Dragging and sliding with a (pretend) finger. Each test runs in whatever shape the device has: a sheet on a phone, a
/// sidebar on an iPad or an open Duo.
@MainActor final class TouchTests: Walk {
    private let tabs = ["https://alpha.example.com/", "https://bravo.example.com/", "https://charlie.example.com/"]

    private func start(_ profile: String, open: [String]? = nil) throws {
        try launch(profile, open: open ?? tabs)
        settle(1.5)
        openTabs()
        wait(app.buttons["Wikipedia"])
        settle(0.8)
    }

    func testReorderTabs() throws {
        try start("reorder")
        let alpha = row("alpha"), charlie = row("charlie")
        XCTAssertLessThan(alpha.frame.minY, charlie.frame.minY)
        carry(alpha, to: charlie.at(0.5, 0.95))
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
        let shown = { (b: XCUIElement) in b.exists && self.app.frame.contains(b.frame) }
        until("Work didn’t open") { shown(self.app.buttons["crates.io"]) }
        until("the tabs aren’t in Work") { shown(self.row("alpha")) && shown(self.row("bravo")) }
        shot("moved-space")
    }

    func testReorderSpaces() throws {
        try start("spaces")
        let personal = app.buttons["Personal"].firstMatch, work = app.buttons["Work"].firstMatch
        let before = personal.frame.minX < work.frame.minX
        carry(work, to: personal.middle, hold: 0.4)
        until("the spaces didn’t trade places") { (personal.frame.minX < work.frame.minX) != before }
    }

    /// Scrolling and quick swipes must never pick a tab up, and a drag must never close the sheet.
    func testScrollingIsNotDragging() throws {
        try start("scroll", open: (1...24).map { "https://site\($0).example.com/" })
        let a = row("site2."), b = row("site4.")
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
        app.buttons["close-tabs"].firstMatch.coordinate(withNormalizedOffset: upright ? CGVector(dx: 0.03, dy: 0.5) : CGVector(dx: 0.5, dy: 0.15)).tap()
        until("a tap outside didn’t close the sheet") { !self.sheetOpen }
        // A flick is enough.
        drag(b, b.withOffset(upright ? CGVector(dx: -90, dy: 0) : CGVector(dx: 0, dy: -90)), speed: 1800, hold: 0)
        until("a flick didn’t open the sheet") { self.sheetOpen }
    }

    func testSwipingTheBarChangesSpace() throws {
        try launch("barswipe", open: tabs)
        settle(1.5)
        if sidebarShown { toggle.tap(); settle() }
        let upright = bar.frame.height > bar.frame.width, name = app.buttons.matching(NSPredicate(format: "label ENDSWITH ' space'")).firstMatch
        let before = name.label
        drag(bar.at(upright ? 0.5 : 0.7, upright ? 0.7 : 0.5), bar.at(upright ? 0.5 : 0.25, upright ? 0.3 : 0.5), speed: 900)
        until("the space didn’t change") { name.label != before }
        check(!app.textFields["address"].exists, "the swipe also pressed a button")
        // A swipe that comes back changes nothing.
        let now = name.label
        drag(bar.at(0.5, 0.5), bar.at(upright ? 0.5 : 0.56, upright ? 0.56 : 0.5), speed: 200, hold: 0.3)
        settle(0.6)
        XCTAssertEqual(name.label, now)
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

    private func needsWide() throws { if !wide { throw XCTSkip("this shape has no sidebar") } }

    func testHideAndShowSidebar() throws {
        try start("sidebar", open: ["https://en.wikipedia.org/wiki/Lisbon"])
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
        check(app.buttons["tabs"].isHittable, "the bar should be there instead")
        shot("sidebar-hidden")

        // Pull it back from the grip at the edge, then push it away again.
        let y = web.frame.minY + web.frame.height * 0.6, edge = page.minX
        drag(point(6, y), point(90, y), speed: 300, hold: 0.4)
        settle(0.8)
        check(!sidebarShown, "a short pull that stops should go back")
        drag(point(6, y), point(edge, y), speed: 500, hold: 0.2)
        until("the pull didn’t show the sidebar") { self.sidebarShown }
        settle(0.8)
        XCTAssertEqual(web.frame.width, page.width, accuracy: 2)
        drag(point(edge + 4, y), point(20, y), speed: 500, hold: 0.2)
        until("the push didn’t hide the sidebar") { !self.sidebarShown }

        // It stays hidden the next time.
        settle()
        XCUIDevice.shared.press(.home)
        settle(2)
        app.terminate()
        try launch("sidebar", fresh: false)
        wait(toggle)
        check(!sidebarShown, "the choice wasn’t kept")
    }

    /// With the sidebar hidden, the page keeps its back swipe; the grip still brings the sidebar.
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

    func testBackSwipeWithSidebarHidden() throws {
        try launch("backswipe", open: [linkPage])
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
        // Nothing to go back to: the whole edge brings the sidebar.
        settle()
        drag(point(1, web.minY + web.height * 0.25), point(web.minX + 260, web.minY + web.height * 0.25), speed: 500)
        until("the edge didn’t bring the sidebar") { self.sidebarShown }
    }

    func testSplit() throws {
        try start("split", open: ["https://example.com/", "https://en.wikipedia.org/wiki/Lisbon"])
        try needsWide()
        let stage = app.webViews.firstMatch
        wait(stage, 30)
        settle(2)
        let page = stage.frame, divider = app.descendants(matching: .any)["divider"].firstMatch
        let right = point(page.maxX - page.width * 0.2, page.midY)
        carry(row("wikipedia.org"), to: right, hold: 0.5)
        until("no second page") { divider.exists }
        settle(3)
        shot("split")
        let x = divider.frame.midX
        drag(divider.middle, point(x - page.width * 0.15, divider.frame.midY), speed: 300, hold: 0.2)
        until("the divider didn’t move") { divider.frame.midX < x - 30 }
        settle()
        shot("split-narrow")
        // Out by its handle, back into the list.
        let handle = app.buttons["handle-active"]
        carry(handle, to: app.buttons["New Tab"].at(0.5, 0.95), hold: 0.4)
        until("the split is still there") { !divider.exists }
        settle()

        // And once more, ended by pushing the divider all the way over.
        carry(row("Wikipedia, the").exists ? row("Wikipedia, the") : row("Lisbon"), to: point(page.minX + page.width * 0.2, page.midY), hold: 0.5)
        until("no second page on the other side") { divider.exists }
        settle(0.6)
        drag(divider.middle, point(page.maxX - 10, divider.frame.midY), speed: 700, hold: 0.1)
        until("pushing the divider over didn’t end the split") { !divider.exists }
    }
}
import XCTest

/// Dragging and sliding with a (pretend) finger. Each test runs in whatever shape the device has: a sheet on a phone, a
/// sidebar on an iPad or an open Duo.
@MainActor final class TouchTests: Walk {
    private let tabs = ["https://alpha.example.com/", "https://bravo.example.com/", "https://charlie.example.com/"]

    private func start(_ profile: String, open: [String]? = nil) throws {
        try launch(profile, open: open ?? tabs)
        settle(1.5)
        openTabs()
        wait(app.buttons["Wikipedia"])
        settle(0.8)
    }

    func testReorderTabs() throws {
        try start("reorder")
        let alpha = row("alpha"), charlie = row("charlie")
        XCTAssertLessThan(alpha.frame.minY, charlie.frame.minY)
        carry(alpha, to: charlie.at(0.5, 0.95))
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

    func testToAnotherSpace() throws {
        try start("space")
        carry(row("alpha"), to: app.buttons["Work"].firstMatch.middle, hold: 0.2)
        until("alpha is still here") { !self.row("alpha").exists }
        // Waiting over a space's icon goes there, and the tab can be put down in its list.
        let spot = app.buttons["Work"].firstMatch.middle
        carry(row("bravo"), to: spot, hold: 1.6)
        until("Work didn’t open") { self.app.buttons["crates.io"].exists && self.app.buttons["crates.io"].isHittable }
        until("the tabs aren’t in Work") { self.row("alpha").isHittable && self.row("bravo").isHittable }
        shot("moved-space")
    }

    func testReorderSpaces() throws {
        try start("spaces")
        let personal = app.buttons["Personal"].firstMatch, work = app.buttons["Work"].firstMatch
        let before = personal.frame.minX < work.frame.minX
        carry(work, to: personal.middle, hold: 0.4)
        until("the spaces didn’t trade places") { (personal.frame.minX < work.frame.minX) != before }
    }

    /// Scrolling and quick swipes must never pick a tab up, and a drag must never close the sheet.
    func testScrollingIsNotDragging() throws {
        try start("scroll", open: (1...24).map { "https://site\($0).example.com/" })
        let a = row("site2."), b = row("site4.")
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
        app.buttons["Close"].firstMatch.coordinate(withNormalizedOffset: upright ? CGVector(dx: 0.03, dy: 0.5) : CGVector(dx: 0.5, dy: 0.15)).tap()
        until("a tap outside didn’t close the sheet") { !self.sheetOpen }
        // A flick is enough.
        drag(b, b.withOffset(upright ? CGVector(dx: -90, dy: 0) : CGVector(dx: 0, dy: -90)), speed: 1800, hold: 0)
        until("a flick didn’t open the sheet") { self.sheetOpen }
    }

    func testSwipingTheBarChangesSpace() throws {
        try launch("barswipe", open: tabs)
        settle(1.5)
        if sidebarShown { toggle.tap(); settle() }
        let upright = bar.frame.height > bar.frame.width, name = app.buttons.matching(NSPredicate(format: "label ENDSWITH ' space'")).firstMatch
        let before = name.label
        drag(bar.at(upright ? 0.5 : 0.7, upright ? 0.7 : 0.5), bar.at(upright ? 0.5 : 0.25, upright ? 0.3 : 0.5), speed: 900)
        until("the space didn’t change") { name.label != before }
        check(!app.textFields["address"].exists, "the swipe also pressed a button")
        // A swipe that comes back changes nothing.
        let now = name.label
        drag(bar.at(0.5, 0.5), bar.at(upright ? 0.5 : 0.56, upright ? 0.56 : 0.5), speed: 200, hold: 0.3)
        settle(0.6)
        XCTAssertEqual(name.label, now)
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

    private func needsWide() throws { if !wide { throw XCTSkip("this shape has no sidebar") } }

    func testHideAndShowSidebar() throws {
        try start("sidebar", open: ["https://en.wikipedia.org/wiki/Lisbon"])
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
        check(app.buttons["tabs"].isHittable, "the bar should be there instead")
        shot("sidebar-hidden")

        // Pull it back from the grip at the edge, then push it away again.
        let y = web.frame.minY + web.frame.height * 0.6, edge = page.minX
        drag(point(6, y), point(90, y), speed: 300, hold: 0.4)
        settle(0.8)
        check(!sidebarShown, "a short pull that stops should go back")
        drag(point(6, y), point(edge, y), speed: 500, hold: 0.2)
        until("the pull didn’t show the sidebar") { self.sidebarShown }
        settle(0.8)
        XCTAssertEqual(web.frame.width, page.width, accuracy: 2)
        drag(point(edge + 4, y), point(20, y), speed: 500, hold: 0.2)
        until("the push didn’t hide the sidebar") { !self.sidebarShown }

        // It stays hidden the next time.
        settle()
        XCUIDevice.shared.press(.home)
        settle(2)
        app.terminate()
        try launch("sidebar", fresh: false)
        wait(toggle)
        check(!sidebarShown, "the choice wasn’t kept")
    }

    /// With the sidebar hidden, the page keeps its back swipe; the grip still brings the sidebar.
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

    func testBackSwipeWithSidebarHidden() throws {
        try launch("backswipe", open: [linkPage])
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
        // Nothing to go back to: the whole edge brings the sidebar.
        settle()
        drag(point(1, web.minY + web.height * 0.25), point(web.minX + 260, web.minY + web.height * 0.25), speed: 500)
        until("the edge didn’t bring the sidebar") { self.sidebarShown }
    }

    func testSplit() throws {
        try start("split", open: ["https://example.com/", "https://en.wikipedia.org/wiki/Lisbon"])
        try needsWide()
        let stage = app.webViews.firstMatch
        wait(stage, 30)
        settle(2)
        let page = stage.frame, divider = app.descendants(matching: .any)["divider"].firstMatch
        let right = point(page.maxX - page.width * 0.2, page.midY)
        carry(row("wikipedia.org"), to: right, hold: 0.5)
        until("no second page") { divider.exists }
        settle(3)
        shot("split")
        let x = divider.frame.midX
        drag(divider.middle, point(x - page.width * 0.15, divider.frame.midY), speed: 300, hold: 0.2)
        until("the divider didn’t move") { divider.frame.midX < x - 30 }
        settle()
        shot("split-narrow")
        // Out by its handle, back into the list.
        let handle = app.buttons["handle-active"]
        carry(handle, to: app.buttons["New Tab"].at(0.5, 0.95), hold: 0.4)
        until("the split is still there") { !divider.exists }
        settle()

        // And once more, ended by pushing the divider all the way over.
        carry(row("Wikipedia, the").exists ? row("Wikipedia, the") : row("Lisbon"), to: point(page.minX + page.width * 0.2, page.midY), hold: 0.5)
        until("no second page on the other side") { divider.exists }
        settle(0.6)
        drag(divider.middle, point(page.maxX - 10, divider.frame.midY), speed: 700, hold: 0.1)
        until("pushing the divider over didn’t end the split") { !divider.exists }
    }
}
