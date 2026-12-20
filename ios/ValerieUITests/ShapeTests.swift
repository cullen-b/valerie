import XCTest

/// Where things are and what a swipe does, in whatever shape the device has: upright iPhone, closed and open iPhone Duo, iPad.
@MainActor final class ShapeTests: Walk {
    private let tabs = ["https://alpha.example.com/", "https://bravo.example.com/", "https://charlie.example.com/"]
    private let linkPage = "data:text/html," + ("<meta name=viewport content='width=device-width'><body style='font:28px system-ui;padding:80px 24px;background:#fff'><a href='https://www.iana.org/help/example-domains'>A link to carry</a><p>" + String(repeating: "Words to read. ", count: 60) + "</p>").addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    /// Asks for the whole screen and keeps clear of its edges by itself, as Google does.
    private let coverPage = "data:text/html," + ("<meta name=viewport content='width=device-width,viewport-fit=cover'><style>body{margin:0;padding:env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left);font:17px system-ui;background:#203050;color:#fff}button,input{box-sizing:border-box;width:100%;height:50px;font:17px system-ui;border:0;border-radius:0;background:#c33;color:#fff}div{position:fixed;left:0;right:0;bottom:env(safe-area-inset-bottom);height:50px}input{background:#383}</style><button>Wide</button><p>" + String(repeating: "Words to read. ", count: 900) + "</p><div><input aria-label=Reply placeholder=Reply></div>").addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    private var window: CGRect { app.windows.firstMatch.frame }
    /// An iPhone Duo's controls stand at the side.
    private var strip: Bool { bar.exists && bar.frame.height > bar.frame.width }

    private func start(_ profile: String, open: [String]? = nil, settings: String? = nil) throws {
        try launch(profile, open: open ?? tabs, settings: settings)
        settle(1.5)
        openTabs()
        wait(app.buttons["Wikipedia"])
        settle(0.8)
    }

    // MARK: spaces

    func testOpensInMobile() throws {
        try launch("cold", space: nil)
        wait(bar.exists ? bar : toggle)
        settle(2)
        shot("cold-start")
        XCTAssertEqual(currentSpace, "Mobile")
        openTabs()
        settle(0.6)
        let mobile = app.buttons["Mobile"].firstMatch.frame, personal = app.buttons["Personal"].firstMatch.frame
        check(mobile.minX < personal.minX || mobile.minY < personal.minY, "Mobile isn’t the first space")
        app.buttons["Work"].firstMatch.tap()
        until("Work didn’t open") { self.currentSpace == "Work" }
        // Coming back keeps your place; only a start from scratch goes to Mobile.
        XCUIDevice.shared.press(.home)
        settle(2)
        app.activate()
        settle()
        XCTAssertEqual(currentSpace, "Work")
        XCUIDevice.shared.press(.home)
        settle(2)
        app.terminate()
        try launch("cold", fresh: false, space: nil)
        wait(bar.exists ? bar : toggle)
        settle()
        XCTAssertEqual(currentSpace, "Mobile")
    }

    /// With `space_swipe: controls`, only the controls and the row of spaces change space.
    func testSpaceSwipesOnlyOnTheControls() throws {
        try launch("where", synced: false, open: tabs, settings: "mobile: {space_swipe: controls}\nspaces: [{name: Personal}, {name: Work}]")
        settle(1.5)
        openTabs()
        wait(app.buttons["Close today’s tabs"])
        settle(0.8)
        let list = app.collectionViews.firstMatch.frame, w = min(120, list.width * 0.5)
        func swipe(_ a: XCUICoordinate, _ dx: CGFloat) { drag(a, a.withOffset(CGVector(dx: dx, dy: 0)), speed: 1200); settle(0.9) }
        // Nor is a swipe a tap on what's under it: on New Tab it would open the search field.
        for (name, spot) in [("the Today line", app.buttons["Close today’s tabs"].at(-1, 0.5)), ("New Tab", row("New Tab").middle)] {
            for dx in [-w, w] {
                swipe(spot, dx)
                XCTAssertEqual(currentSpace, "Personal", "swiping \(name) changed the space")
                check((sidebarShown || sheetOpen) && !app.textFields["address"].exists, "swiping \(name) opened something")
            }
        }
        // On a tab it closes or keeps that tab, and nothing more.
        swipe(row("alpha").middle, -w)
        until("the swipe didn’t close it") { !self.row("alpha").exists }
        _ = still("bravo")
        settle(0.5)
        _ = still("bravo")
        swipe(row("bravo").middle, w)
        check(row("bravo").exists && row("bravo").frame.maxY <= app.buttons["Close today’s tabs"].frame.minY + 4, "the swipe didn’t keep it")
        XCTAssertEqual(currentSpace, "Personal", "swiping a tab changed the space")
        check(sidebarShown || sheetOpen, "a swipe on a tab closed the list")
        if !strip {
            // Mobile is before it, Work after it.
            let spaces = app.buttons["Personal"].firstMatch.middle
            swipe(spaces, -160)
            until("the row of spaces didn’t change space") { self.currentSpace == "Work" }
            swipe(spaces, 24)
            XCTAssertEqual(currentSpace, "Work", "a small move was enough")
            swipe(spaces, 160)
            until("the row of spaces didn’t go back") { self.currentSpace == "Personal" }
        }
        if sheetOpen { close() }
        guard bar.exists else { return }
        func along(_ d: CGFloat) { let m = bar.middle; drag(m, m.withOffset(strip ? CGVector(dx: 0, dy: d) : CGVector(dx: d, dy: 0)), speed: 900); settle(0.7) }
        along(-130)
        until("the controls didn’t change space") { self.currentSpace == "Work" }
        along(130)
        until("the controls didn’t go back") { self.currentSpace == "Personal" }
        shot("space-swiped")
    }

    /// Blank space in the tab list changes space; tabs, tiles and folders never do.
    func testSpaceSwipesOnBlankSpace() throws {
        try start("blank", open: [tabs[0]])
        let list = app.collectionViews.firstMatch.frame, w = min(130, list.width * 0.5)
        func swipe(_ a: XCUICoordinate, _ dx: CGFloat) { drag(a, a.withOffset(CGVector(dx: dx, dy: 0)), speed: 1200); settle(0.9) }
        // To the right a kept tab has nothing to do, and that isn't a swipe for the space either.
        for (name, spot) in [("a tile", app.buttons["Wikipedia"].middle), ("a folder", row("Trips").middle), ("a saved tab", row("Swift").middle), ("New Tab", row("New Tab").middle)] {
            for dx in name.hasSuffix("tab") ? [w] : [-w, w] {
                swipe(spot, dx)
                XCTAssertEqual(currentSpace, "Personal", "swiping \(name) changed the space")
            }
        }
        check(row("alpha").exists && (sidebarShown || sheetOpen) && !app.textFields["address"].exists, "a swipe did something else")
        var spots = [("the Today line", app.buttons["Close today’s tabs"].at(-1, 0.5))]
        let below = row("alpha").frame.maxY + 60
        if below < list.maxY - 20, sidebarShown || strip { spots.append(("below the tabs", point(list.midX, below))) }
        for (name, spot) in spots {
            swipe(spot, -w)
            until("\(name) didn’t change the space") { self.currentSpace == "Work" }
            check(sidebarShown || sheetOpen, "\(name) closed the list")
            swipe(point(list.midX, sidebarShown || strip ? below : app.staticTexts["Today"].frame.midY), w)
            until("\(name) didn’t go back") { self.currentSpace == "Personal" }
        }
        print("BLANK " + spots.map(\.0).joined(separator: ", "))
    }

    func testSpaceSwipesAnywhere() throws {
        try launch("anywhere", synced: false, open: tabs, settings: "mobile: {space_swipe: anywhere}")
        settle(1.5)
        openTabs()
        let line = app.buttons["Close today’s tabs"]
        wait(line)
        settle(0.8)
        let a = line.at(-1, 0.5)
        drag(a, a.withOffset(CGVector(dx: -120, dy: 0)), speed: 1200)
        until("the list didn’t change space") { self.currentSpace == "School" }
    }

    // MARK: a tab's row

    func testCloseButton() throws {
        try start("x")
        let x = app.buttons["Close alpha.example.com"], alpha = row("alpha").frame
        wait(x)
        check(x.frame.width > 43.9 && x.frame.height > 43.9 && alpha.height <= 50, "the x is \(x.frame), the row \(alpha)")
        // On an open Duo the third one is just out of sight.
        let count = app.buttons.matching(identifier: "close-tab").count
        check(count == 2 || count == 3, "only open tabs have an x, but there are \(count)")
        shot("close-buttons")
        x.tap()
        until("the x didn’t close it") { !self.row("alpha").exists }
        check(row("bravo").exists && row("charlie").exists && (sidebarShown || sheetOpen), "the x did something else too")
        // It's in the list of closed tabs, and the next row's x is where you'd look for it.
        app.buttons["Close bravo.example.com"].tap()
        until("the second x didn’t close it") { !self.row("bravo").exists }
    }

    /// The x of the next tab comes to your finger, and the list only gets shorter once you stop.
    func testClosingSeveralInOnePlace() throws {
        try start("closing", open: ["alpha", "bravo", "charlie", "delta"].map { "https://\($0).example.com/" })
        let x = app.buttons["Close alpha.example.com"]
        wait(x)
        let f = x.frame, before = row("New Tab").frame.minY
        // Made-up quick taps don't reach an open iPhone Duo, and its list never changes height.
        if sidebarShown { for _ in 0..<3 { point(f.midX, f.midY).tap() } } else { taps(CGPoint(x: f.midX, y: f.midY), times: 3) }
        until("three taps didn’t close three tabs") { !self.row("alpha").exists && !self.row("bravo").exists && !self.row("charlie").exists }
        check(row("delta").exists && !app.textFields["address"].exists && (sidebarShown || sheetOpen), "the taps did something else too")
        settle(2)
        shot("closed-three")
        // Only the sheet at the bottom is as tall as what's in it.
        if sheetOpen, !strip { check(row("New Tab").frame.minY > before + 100, "the sheet kept its height") }
    }

    /// Where a swipe starts with the whole row ahead of it. The row's button is only as wide as its title.
    private func onRow(_ name: String, closing: Bool) -> CGPoint {
        let list = app.collectionViews.firstMatch.frame
        return CGPoint(x: closing ? list.maxX - 70 : list.minX + 40, y: still(name).midY)
    }

    /// A row's place once the list has stopped moving: the sheet gets shorter after a tab closes, and the rows move down with it.
    private func still(_ name: String) -> CGRect {
        var was = row(name).frame
        for _ in 0..<20 {
            settle(0.25)
            let now = row(name).frame
            if now == was { break }
            was = now
        }
        return was
    }

    /// Past the point where letting go does it.
    private var past: CGFloat { app.collectionViews.firstMatch.frame.width * 0.42 + 40 }

    private func slide(_ name: String, _ dx: CGFloat, hold: Double = 0.1) {
        let p = onRow(name, closing: dx < 0), a = point(p.x, p.y)
        drag(a, a.withOffset(CGVector(dx: dx, dy: 0)), speed: 500, hold: hold)
        settle(0.7)
    }

    func testSwipeCloses() throws {
        try start("swipe-close")
        let shown = app.buttons["swipe-close"], far = -past, x0 = sidebarShown ? toggle.frame : .zero
        slide("alpha", -60)
        check(shown.exists && row("alpha").exists, "a short swipe should show the button")
        shot("swipe-close")
        // A tap anywhere else puts it back and opens nothing.
        row("charlie").at(0.4, 0.5).tap()
        until("the row stayed aside") { !shown.exists }
        check(sidebarShown || sheetOpen, "the tap that put the row back opened a tab")
        slide("alpha", -60)
        shown.tap()
        until("the button didn’t close it") { !self.row("alpha").exists }
        settle(0.7)
        slide("bravo", far)
        until("a long swipe didn’t close it") { !self.row("bravo").exists && !shown.exists }
        // Out past the point and back again: nothing.
        let c = onRow("charlie", closing: true)
        stroke([c, CGPoint(x: c.x + far, y: c.y), CGPoint(x: c.x - 4, y: c.y)])
        settle(0.7)
        check(row("charlie").exists && !shown.exists, "dragging back still closed it")
        XCTAssertEqual(currentSpace, "Personal")
        if sidebarShown { XCTAssertEqual(toggle.frame, x0, "a swipe on a row moved the sidebar") }
        check(sidebarShown || sheetOpen, "a swipe on a row closed the list")
    }

    /// From anywhere on the row: near either edge, and as a flick. A slow short drag only shows the button.
    func testSwipesFromAnywhere() throws {
        try start("swipe-far", open: ["alpha", "bravo", "charlie", "delta", "echo"].map { "https://\($0).example.com/" })
        let today = app.buttons["Close today’s tabs"], r = row("alpha").frame, right = app.buttons["Close alpha.example.com"].frame.maxX
        func go(_ name: String, from x: CGFloat, by dx: CGFloat, speed: XCUIGestureVelocity, hold: Double) {
            let a = point(x, still(name).midY)
            drag(a, a.withOffset(CGVector(dx: dx, dy: 0)), speed: speed, hold: hold)
            settle(0.7)
        }
        // Near the left edge there can be little way to the left; near the right one, little to the right. A finger may go on
        // past the list, up to the edge of the screen.
        go("alpha", from: r.minX + 70, by: -min(140, r.minX + 62), speed: 400, hold: 0.2)
        until("a swipe from near the left edge didn’t close it") { !self.row("alpha").exists }
        go("bravo", from: right - 60, by: min(140, window.width - right + 52), speed: 400, hold: 0.2)
        until("a swipe from near the right edge didn’t keep it") { self.row("bravo").exists && self.row("bravo").frame.maxY <= today.frame.minY + 4 }
        go("charlie", from: r.midX, by: -70, speed: 2500, hold: 0)
        until("a flick didn’t close it") { !self.row("charlie").exists }
        go("delta", from: r.midX, by: 70, speed: 2500, hold: 0)
        until("a flick didn’t keep it") { self.row("delta").exists && self.row("delta").frame.maxY <= today.frame.minY + 4 }
        go("echo", from: right - 60, by: -60, speed: 200, hold: 0.2)
        check(row("echo").exists && app.buttons["swipe-close"].exists, "a slow short drag should only show the button")
    }

    func testSwipeKeeps() throws {
        try start("swipe-keep")
        let shown = app.buttons["swipe-keep"], far = past, today = app.buttons["Close today’s tabs"]
        slide("alpha", 60)
        check(shown.exists, "a short swipe should show the button")
        shot("swipe-keep")
        shown.tap()
        until("the button didn’t keep it") { self.row("alpha").exists && self.row("alpha").frame.maxY <= today.frame.minY + 4 }
        wait(app.staticTexts["Kept"], 3)
        let b = onRow("bravo", closing: false)
        stroke([b, CGPoint(x: b.x + far, y: b.y), CGPoint(x: b.x + 4, y: b.y)])
        settle(0.7)
        check(row("bravo").frame.minY > today.frame.minY && !shown.exists, "dragging back still kept it")
        slide("bravo", far)
        until("a long swipe didn’t keep it") { self.row("bravo").exists && self.row("bravo").frame.maxY <= today.frame.minY + 4 }
        app.buttons["Undo"].tap()
        until("Undo didn’t put it back") { self.row("bravo").frame.minY > today.frame.minY }
        // A kept tab has nothing more to keep: it holds back and stays.
        slide("Swift", far)
        check(!shown.exists && row("Swift").frame.maxY <= today.frame.minY + 4, "keeping a kept tab did something")
        XCTAssertEqual(currentSpace, "Personal")
    }

    /// In the Mobile space, what you keep is a tile.
    func testSwipeKeepsInMobile() throws {
        try launch("swipe-tile", open: ["https://alpha.example.com/"], space: "Mobile")
        settle(1.5)
        openTabs()
        wait(row("alpha"))
        settle(0.8)
        slide("alpha", past)
        until("it isn’t a tile") { self.row("alpha").exists && self.row("alpha").frame.width < 120 }
        wait(app.staticTexts["Saved to Mobile"], 3)
    }

    // MARK: the screen

    func testPagesFillTheScreen() throws {
        try launch("fill", open: [linkPage])
        let web = app.webViews.firstMatch, link = app.webViews.links.firstMatch
        wait(link, 40)
        settle(1.5)
        if toggle.exists {
            if !sidebarShown { toggle.tap(); settle() }
            shot("fill-sidebar")
            XCTAssertEqual(web.frame.minX, 0, accuracy: 1)
            XCTAssertEqual(web.frame.height, window.height, accuracy: 1)
            let s = app.otherElements["sidebar"].frame
            check(s.minX >= web.frame.maxX - 2 && s.midX > window.midX, "the sidebar isn’t on the right: \(s)")
            toggle.tap()
            settle()
        }
        XCTAssertEqual(web.frame.width, window.width, accuracy: 1)
        XCTAssertEqual(web.frame.height, window.height, accuracy: 1)
        let text = app.webViews.staticTexts.allElementsBoundByIndex.map(\.frame).reduce(CGRect.null) { $0.union($1) }
        check(text.minX >= 8 && text.maxX <= window.width - (strip ? 80 : 8), "what you read isn’t clear of the sides: \(text)")
        shot("fill")
        if strip {
            check(bar.frame.minX > window.width - 90 && bar.frame.maxX <= window.width && bar.frame.minY > 60, "the controls aren’t in the Duo’s strip: \(bar.frame)")
        } else {
            XCTAssertEqual(bar.frame.midX, window.midX, accuracy: 1)
            check(bar.frame.maxY < window.height - 8 && bar.frame.minY > window.height - 110, "the bar isn’t at the bottom: \(bar.frame)")
        }
    }

    /// A page that looks after the edges itself gets all the room up to the controls, and leaves none of it free twice.
    func testPagesUseAllTheRoom() throws {
        try launch("room", open: [coverPage])
        let wide = app.webViews.buttons["Wide"], reply = app.webViews.textFields["Reply"]
        wait(wide, 40)
        settle(1.5)
        if toggle.exists, sidebarShown { toggle.tap(); settle(1.5) }
        shot("room")
        let right = strip ? bar.frame.minX : window.maxX, w = wide.frame
        check(w.minX < 1 && w.maxX <= right + 1 && w.maxX >= right - 12, "the page is \(w.minX) to \(w.maxX) wide, the controls start at \(right)")
        check(w.minY < 90, "the page starts at \(w.minY)")
        let low = strip ? window.maxY : bar.frame.minY
        check(reply.frame.maxY <= low + 1 && reply.frame.maxY >= low - 44, "what the page keeps at the bottom ends at \(reply.frame.maxY) of \(low)")
        reply.tap()
        settle(1.5)
        let keys = app.keyboards.firstMatch
        shot("room-typing")
        if keys.exists, keys.frame.height > 100 { check(reply.frame.maxY <= keys.frame.minY + 1, "the keyboard at \(keys.frame.minY) covers the field, which ends at \(reply.frame.maxY)") }
        // The keyboard's own toolbar floats above it.
        let done = app.buttons["Done"].firstMatch
        if done.exists { check(reply.frame.maxY <= done.frame.minY + 8, "the toolbar at \(done.frame.minY) covers the field, which ends at \(reply.frame.maxY)") } else { print("no toolbar over the keyboard") }
    }

    /// The bar at the bottom starts with Reload, where the space's icon was. With no page, the search field takes its place.
    func testReloadInTheBar() throws {
        let page = "data:text/html," + "<meta name=viewport content='width=device-width'><h1 id=a></h1><p>Words to read.</p><script>a.textContent='Time '+Date.now()</script>".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        func bottom() throws {
            if sidebarShown { toggle.tap(); settle() }
            guard bar.exists, !strip else { throw XCTSkip("no bar at the bottom") }
        }
        try launch("reload", synced: false, open: [page], settings: "spaces: [{name: Personal}, {name: Work}]")
        let time = app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Time'")).firstMatch
        wait(time, 40)
        settle()
        try bottom()
        let reload = bar.buttons["Reload"], search = app.buttons["search"].firstMatch, before = time.label
        check(reload.exists && reload.frame.width > 43.9 && reload.frame.height > 43.9 && abs(reload.frame.minX - bar.frame.minX) < 2, "Reload isn’t at the left end: \(reload.frame)")
        check(!app.buttons.matching(NSPredicate(format: "label ENDSWITH ' space'")).firstMatch.exists, "the space’s icon is still there")
        shot("bar-page")
        reload.tap()
        until("the page didn’t reload", 10) { time.exists && time.label != before }
        // A swipe that starts on the button changes space and presses nothing.
        let at = time.label, here = currentSpace
        drag(reload.middle, reload.middle.withOffset(CGVector(dx: 170, dy: 0)), speed: 900)
        settle()
        if currentSpace == here { drag(bar.at(0.8, 0.5), bar.at(0.3, 0.5), speed: 900); settle() }
        check(currentSpace != here, "swiping the bar didn’t change space")
        check(!reload.exists && abs(search.frame.minX - bar.frame.minX) < 2, "the search field isn’t the whole bar: \(search.frame)")
        shot("bar-no-page")
        drag(bar.at(here == "Work" ? 0.7 : 0.3, 0.5), bar.at(here == "Work" ? 0.2 : 0.8, 0.5), speed: 900)
        settle()
        if currentSpace != here { drag(bar.at(0.7, 0.5), bar.at(0.2, 0.5), speed: 900); settle() }
        XCTAssertEqual(currentSpace, here)
        check(time.label == at, "the swipe reloaded the page")
        app.buttons["tabs"].press(forDuration: 0.9)
        wait(app.buttons["Start Page"])
        app.buttons["Start Page"].tap()
        until("the page is still there") { !reload.exists }

        try launch("reload-off", synced: false, open: [page], settings: "mobile: {bar: {reload_button: false, space_button: true}}\nspaces: [{name: Personal}, {name: Work}]")
        wait(time, 40)
        settle()
        try bottom()
        check(bar.buttons["\(currentSpace) space"].exists && !bar.buttons["Reload"].exists, "the settings don’t bring the space’s icon back")
        shot("bar-space-button")
    }

    /// The mark on the space you're in: first, in the middle and last.
    func testSpaceMark() throws {
        try launch("mark", space: "Mobile")
        settle(1.5)
        if !strip { openTabs() }
        for name in ["Mobile", "Work", "Reading"] {
            let b = (strip ? bar : app).buttons[name].firstMatch
            guard b.exists else { continue }
            b.tap()
            until("\(name) isn’t marked") { b.isSelected }
            settle(0.7)
            shot("mark-" + name)
        }
    }

    func testStripHasTheControls() throws {
        try launch("strip", synced: false, open: [linkPage], settings: "mobile: {clock_in_sidebar: false}\nspaces: [{name: Personal}, {name: Work}]")
        wait(app.webViews.links.firstMatch, 40)
        settle()
        guard strip else { throw XCTSkip("only an iPhone Duo has a strip") }
        for shown in toggle.exists ? [true, false] : [false] {
            if toggle.exists, sidebarShown != shown { toggle.tap(); settle() }
            let wanted = [bar.buttons["Back"], bar.buttons["Reload"], bar.buttons["save-page"], bar.buttons["search"], bar.buttons["Work"], toggle.exists ? toggle : bar.buttons["tabs"]]
            for b in wanted { check(b.exists && b.frame.minX > window.width - 84 && b.frame.height >= 38, "not in the strip: \(b)") }
            let all = wanted.map(\.frame)
            for (i, a) in all.enumerated() { for b in all[(i + 1)...] { check(!a.insetBy(dx: 1, dy: 1).intersects(b.insetBy(dx: 1, dy: 1)), "controls overlap: \(a) \(b)") } }
        }
        // Below the clock the whole strip is the app's, next to the buttons as well.
        let edge = point(window.width - 5, bar.frame.midY)
        drag(edge, edge.withOffset(CGVector(dx: 0, dy: -130)), speed: 900)
        until("a swipe at the very edge didn’t change space") { self.currentSpace == "Work" }
    }

    /// An open iPhone Duo: the clock is in the sidebar's top row with Back and Forward, and pages have the rest.
    func testClockInTheSidebar() throws {
        try launch("clock", open: [linkPage])
        let web = app.webViews.firstMatch
        wait(app.webViews.links.firstMatch, 40)
        settle()
        guard toggle.exists, env["DEVICE"]?.hasPrefix("open") == true else { throw XCTSkip("only an open iPhone Duo") }
        var seen: Set<String> = []
        for pose in ["landscape-left", "portrait"] {
            turn(pose)
            if !sidebarShown { toggle.tap(); settle() }
            let w = window, name = w.width > w.height ? "wide" : "upright", side = app.otherElements["sidebar"]
            seen.insert(name)
            shot("clock-\(name)")
            let all = ["Settings", "Back", "Forward", "Reload"].map { side.buttons[$0].frame }
            print("CLOCKROW \(name) window \(w) sidebar \(side.frame) web \(web.frame) buttons \(all)")
            for (i, a) in all.enumerated() {
                check(a.width > 43.9 && a.height > 43.9 && side.frame.insetBy(dx: -1, dy: -1).contains(a), "\(name): a button is too small or outside: \(a)")
                // The clock and its mark stand at the right end of the first row.
                check(a.minY >= 70 || a.maxX <= w.width - 120, "\(name): a button is under the clock: \(a)")
                for b in all[(i + 1)...] { check(!a.insetBy(dx: 1, dy: 1).intersects(b.insetBy(dx: 1, dy: 1)), "\(name): buttons overlap") }
            }
            check(all[1].minY < 70 && abs(all[1].midY - all[2].midY) < 1, "\(name): Back and Forward aren’t next to the clock: \(all)")
            if name == "wide" { check(w.width - web.frame.width < w.width * 0.285, "the sidebar takes \(w.width - web.frame.width) points") }
            let link = app.webViews.links.firstMatch, top = link.frame.minY
            check(abs(web.frame.minY) < 1 && top < 130, "\(name): an empty band above the page: \(top)")
            toggle.tap()
            settle()
            check(link.frame.minY > top + 60, "\(name): the page starts under the clock: \(link.frame.minY)")
            XCTAssertEqual(web.frame.size, w.size)
            check(bar.frame.maxY < w.height && bar.frame.minY > w.height - 110, "\(name): the bar isn’t at the bottom")
            shot("clock-\(name)-hidden")
            toggle.tap()
            settle()
            XCTAssertEqual(link.frame.minY, top, accuracy: 1, "\(name): the band came back")
        }
        if env["SNAP"] != nil { XCTAssertEqual(seen, ["wide", "upright"]) }
    }

    /// Scrolling down takes the clock away with the bar, and scrolling up brings both back.
    func testClockHidesWhileScrolling() throws {
        try launch("clock-scroll", open: ["data:text/html," + ("<meta name=viewport content='width=device-width'><body style='font:28px system-ui;padding:24px'>" + String(repeating: "<p>Words to read.</p>", count: 120)).addingPercentEncoding(withAllowedCharacters: .alphanumerics)!])
        let web = app.webViews.firstMatch
        wait(web.staticTexts.firstMatch, 40)
        guard toggle.exists, env["DEVICE"]?.hasPrefix("open") == true else { throw XCTSkip("only an open iPhone Duo") }
        if sidebarShown { toggle.tap() }
        settle(1.5)
        let at = bar.frame.minY
        web.swipeUp()
        settle(1.5)
        shot("clock-scrolled")
        check(!bar.isHittable || bar.frame.minY > at + 40, "the bar stayed")
        web.swipeDown(velocity: .slow)
        settle(1.5)
        shot("clock-back")
        check(abs(bar.frame.minY - at) < 2, "the bar didn’t come back")
    }

    func testHomeGestureStaysTheSystems() throws {
        try launch("home", open: tabs)
        settle(2)
        guard bar.exists, !strip else { throw XCTSkip("no bar at the bottom") }
        drag(point(window.midX, window.height - 2), point(window.midX, window.height * 0.4), speed: 2500)
        // The Home Screen, or the row of open apps when the finger was slow.
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard"), card = system.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH 'card:dev.valerie'")).firstMatch
        until("the system’s swipe home didn’t work", 20) { card.exists || self.app.state != .runningForeground }
        app.activate()
        settle()
        check(!sheetOpen, "the swipe home opened the list too")
    }

    func testPullingTheListDownCloses() throws {
        try launch("pull", open: (1...24).map { "https://site\($0).example.com/" })
        settle(1.5)
        openTabs()
        guard sheetOpen, !strip else { throw XCTSkip("no sheet at the bottom") }
        settle(0.6)
        let list = app.collectionViews.firstMatch, top = point(window.midX, list.frame.minY + 60)
        drag(top, top.withOffset(CGVector(dx: 0, dy: 60)), speed: 200, hold: 0.5)
        settle(0.7)
        check(sheetOpen, "a short pull closed it")
        // Scrolled down, pulling scrolls back up first.
        drag(list.at(0.5, 0.8), list.at(0.5, 0.1), speed: 900)
        settle()
        drag(top, top.withOffset(CGVector(dx: 0, dy: 90)), speed: 500)
        settle(0.6)
        check(sheetOpen, "scrolling up closed it")
        list.swipeDown(velocity: .fast)
        settle(1.5)
        if sheetOpen { drag(top, top.withOffset(CGVector(dx: 0, dy: 300)), speed: 1200) }
        until("pulling the list down didn’t close it") { !self.sheetOpen }
    }

    /// The old look is one setting away.
    func testCardsAndLeftSidebar() throws {
        try launch("cards", synced: false, open: [linkPage], settings: "mobile: {edge_to_edge: false, sidebar_side: left, bar: {position: beside}}")
        let web = app.webViews.firstMatch
        wait(web.links.firstMatch, 40)
        settle(1.5)
        shot("cards")
        check(web.frame.width < window.width || web.frame.minY > 0, "still edge to edge")
        if toggle.exists, sidebarShown { check(app.otherElements["sidebar"].frame.midX < window.midX, "the sidebar isn’t on the left") }
    }

    private func close() {
        app.buttons["close-tabs"].firstMatch.coordinate(withNormalizedOffset: strip ? CGVector(dx: 0.03, dy: 0.5) : CGVector(dx: 0.5, dy: 0.08)).tap()
        until("the list stayed open") { !self.sheetOpen }
        settle(0.5)
    }
}
