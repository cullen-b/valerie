import XCTest

/// Where things are and what a swipe does, in whatever shape the device has: upright iPhone, closed and open iPhone Duo, iPad.
@MainActor final class ShapeTests: Walk {
    private let tabs = ["https://alpha.example.com/", "https://bravo.example.com/", "https://charlie.example.com/"]
    private let linkPage = "data:text/html," + ("<meta name=viewport content='width=device-width'><body style='font:28px system-ui;padding:80px 24px;background:#fff'><a href='https://www.iana.org/help/example-domains'>A link to carry</a><p>" + String(repeating: "Words to read. ", count: 60) + "</p>").addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    /// Asks for the whole screen and keeps clear of its edges by itself, as Google does.
    private let coverPage = "data:text/html," + ("<meta name=viewport content='width=device-width,viewport-fit=cover'><style>body{margin:0;padding:env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left);font:17px system-ui;background:#203050;color:#fff}button,input{box-sizing:border-box;width:100%;height:50px;font:17px system-ui;border:0;border-radius:0;background:#c33;color:#fff}div{position:fixed;left:0;right:0;bottom:env(safe-area-inset-bottom);height:50px}input{background:#383}</style><button>Wide</button><p>" + String(repeating: "Words to read. ", count: 900) + "</p><div><input aria-label=Reply placeholder=Reply></div>").addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    private var window: CGRect { app.windows.firstMatch.frame }
    /// An iPhone Duo's controls stand at the side.
    private var stripControl: XCUIElement { bar.buttons["Settings"].exists ? bar.buttons["Settings"] : bar.buttons["search"] }
    private var strip: Bool { bar.exists && bar.frame.height > bar.frame.width }

    private var folded: Bool { env["DEVICE"]?.hasPrefix("closed") == true }
    private var unfolded: Bool { env["DEVICE"]?.hasPrefix("open") == true }

    private func start(_ profile: String, open: [String]? = nil, settings: String? = nil) throws {
        try launch(profile, open: open ?? tabs, settings: settings)
        stand(wide: false)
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

    /// The list is always the one of the space you're in, however you got there and whatever happened on the way: while the app
    /// opens, the sidebar still grows to its width.
    func testListBelongsToTheSpace() throws {
        let first = ["Personal": "Swift", "Work": "Apple Developer", "Garden": "Tomato"]
        var wrong: [String] = []
        /// The space's own tab is in the list you see, not beside it.
        func look(_ space: String, _ when: String) {
            let r = row(first[space]!), area = sidebarShown ? app.otherElements["sidebar"].firstMatch.frame : app.windows.firstMatch.frame
            var ok = false
            for _ in 0..<12 where !ok {
                ok = currentSpace == space && r.exists && area.contains(CGPoint(x: r.frame.midX, y: r.frame.midY))
                if !ok { settle(0.25) }
            }
            print("LIST \(env["DEVICE"] ?? "") \(when): \(ok ? "right" : "WRONG"), in \(currentSpace), \(r.exists ? r.frame : .zero) in \(area)")
            if !ok { wrong.append(when); shot("list-wrong-\(wrong.count)") }
        }
        func icon(_ name: String) -> XCUICoordinate { app.buttons[name].firstMatch.middle }
        for space in ["Work", "Work"] {
            try launch("belongs", space: space)
            openTabs()
            settle(1)
            look(space, "opening in \(space)")
        }
        shot("list-belongs")

        try start("belongs", open: [tabs[0]])
        look("Personal", "opening in Personal")
        for space in ["Work", "Garden", "Work", "Personal"] {
            icon(space).tap()
            look(space, "its icon, to \(space)")
        }
        let w = min(150, app.collectionViews.firstMatch.frame.width * 0.55)
        drag(todayLine.middle, todayLine.middle.withOffset(CGVector(dx: -w, dy: 0)), speed: 1200)
        look("Work", "a swipe on")
        drag(todayLine.middle, todayLine.middle.withOffset(CGVector(dx: w, dy: 0)), speed: 1200)
        look("Personal", "a swipe back")

        // Quick taps, without waiting for the slide. They don't turn with an open iPhone Duo's screen, so there this finds out which way.
        let size = app.windows.firstMatch.frame.size
        let turns: [(CGPoint) -> CGPoint] = [{ $0 }, { CGPoint(x: size.height - $0.y, y: $0.x) }, { CGPoint(x: $0.y, y: size.width - $0.x) }]
        func at(_ e: XCUIElement) -> CGPoint { CGPoint(x: e.frame.midX, y: e.frame.midY) }
        let work = at(app.buttons["Work"].firstMatch), personal = at(app.buttons["Personal"].firstMatch)
        let turn = turns.first { t in
            taps(t(work), times: 1, every: 1)
            return currentSpace == "Work"
        }
        if let turn {
            // The icons move to keep the space in the middle, so each tap is where its icon was before.
            look("Work", "a quick tap")
            let back = at(app.buttons["Personal"].firstMatch), on = at(app.buttons["Garden"].firstMatch)
            for round in 1...2 {
                taps(turn(on), times: 1, every: 0.1)
                taps(turn(round == 1 ? back : personal), times: 1, every: 0.1)
                settle(1.2)
                look(currentSpace, "two icons in a row, \(round)")
                icon("Work").tap()
                look("Work", "back in Work, \(round)")
            }
            if sidebarShown {
                // The sidebar goes and comes while the list slides.
                let t = at(toggle)
                taps(turn(on), times: 1, every: 0)
                taps(turn(t), times: 1, every: 0.15)
                settle(1.5)
                openTabs()
                look("Garden", "the sidebar hidden on the way")
                icon("Work").tap()
                look("Work", "and back")
            }
            icon("Personal").tap()
            look("Personal", "back in Personal")
        } else { print("LIST \(env["DEVICE"] ?? "") no quick taps here") }

        // Carried near the side, where the system would scroll to the next space by itself.
        let list = app.collectionViews.firstMatch.frame, a = row("alpha")
        carry(a, to: point((sidebarShown ? app.otherElements["sidebar"].firstMatch.frame.maxX : list.maxX) - 10, a.frame.midY), hold: 1.5)
        settle(1)
        look("Personal", "a tab carried to the side")
        XCTAssertEqual(wrong, [])
    }

    /// With `space_swipe: controls`, only the controls and the row of spaces change space.
    func testSpaceSwipesOnlyOnTheControls() throws {
        try launch("where", synced: false, open: tabs, settings: "mobile: {space_swipe: controls}\nspaces: [{name: Personal}, {name: Work}]")
        settle(1.5)
        openTabs()
        wait(todayLine)
        settle(0.8)
        let list = app.collectionViews.firstMatch.frame, w = min(120, list.width * 0.5)
        func swipe(_ a: XCUICoordinate, _ dx: CGFloat) { drag(a, a.withOffset(CGVector(dx: dx, dy: 0)), speed: 1200); settle(0.9) }
        // Nor is a swipe a tap on what's under it: on New Tab it would open the search field.
        for (name, spot) in [("the Today line", todayLine.middle), ("New Tab", row("New Tab").middle)] {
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
        check(row("bravo").exists && row("bravo").frame.maxY <= todayLine.frame.minY + 4, "the swipe didn’t keep it")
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
        // In a strip the spaces' icons scroll that way, so this is on the buttons below them.
        func along(_ d: CGFloat) { let m = strip ? stripControl.middle : bar.middle; drag(m, m.withOffset(strip ? CGVector(dx: 0, dy: d) : CGVector(dx: d, dy: 0)), speed: 900); settle(0.7) }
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
        for (name, spot) in [("a tile", app.buttons["Wikipedia"].middle), ("a saved tab", row("Swift").middle), ("New Tab", row("New Tab").middle)] {
            for dx in name.hasSuffix("tab") ? [w] : [-w, w] {
                swipe(spot, dx)
                XCTAssertEqual(currentSpace, "Personal", "swiping \(name) changed the space")
            }
        }
        check(row("alpha").exists && (sidebarShown || sheetOpen) && !app.textFields["address"].exists, "a swipe did something else")
        var spots = [("the Today line", todayLine.middle)]
        let below = row("alpha").frame.maxY + 60
        if below < list.maxY - 20, sidebarShown { spots.append(("below the tabs", point(list.midX, below))) }
        for (name, spot) in spots {
            swipe(spot, -w)
            until("\(name) didn’t change the space") { self.currentSpace == "Work" }
            check(sidebarShown || sheetOpen, "\(name) closed the list")
            swipe(point(list.midX, sidebarShown ? below : todayLine.frame.midY), w)
            until("\(name) didn’t go back") { self.currentSpace == "Personal" }
        }
        print("BLANK " + spots.map(\.0).joined(separator: ", "))
    }

    /// Every pinned tile is in view, and each row of them fills the list: the first one once took a whole row and hid the others.
    func testPinnedTilesFillTheirRows() throws {
        // An open iPhone Duo has its clock in the sidebar, or in the strip with the controls.
        for clock in unfolded ? [true, false] : [true] { for count in [2, 4, 7] {
            try launch("tiles-\(count)\(clock ? "" : "-strip")", open: [tabs[0]], atTheSide: unfolded, mobile: "clock_in_sidebar: \(clock)") { json in
                var spaces = json["spaces"] as! [[String: Any]]
                spaces[0]["tree"] = (1...count).map { ["type": "tab", "title": "Tile \($0)", "url": "https://tile-\($0).example.com/"] }
                json["spaces"] = spaces
            }
            settle(1.5)
            openTabs()
            wait(app.collectionViews.buttons["Tile 1"])
            settle(0.8)
            shot("tiles-\(count)\(clock ? "" : "-strip")")
            if !clock { check(strip, "the controls aren’t in the strip") }
            let list = app.collectionViews.firstMatch.frame
            let tiles = (1...count).map { app.collectionViews.buttons["Tile \($0)"] }
            for t in tiles { check(t.exists && list.insetBy(dx: -1, dy: -1).contains(t.frame), "\(count) tiles: one isn’t in view: \(t), list \(list)") }
            let frames = tiles.map(\.frame)
            print("TILES \(count): \(frames) in \(list)")
            for start in stride(from: 0, to: count, by: 4) {
                let row = frames[start..<min(start + 4, count)], first = row.first!, last = row.last!
                check(row.allSatisfy { abs($0.midY - first.midY) < 1 && abs($0.width - first.width) < 1.5 }, "\(count) tiles: a row isn’t even: \(row)")
                check(zip(row.dropFirst(), row).allSatisfy { $0.minX > $1.maxX }, "\(count) tiles: they overlap: \(row)")
                check(first.minX - list.minX < 40 && list.maxX - last.maxX < 40, "\(count) tiles: a row isn’t full: \(row) in \(list)")
            }
        } }
    }

    /// Opening and closing a long folder at the top, scrolled or not, leaves every folder below it the same distance apart:
    /// they once kept gaps.
    func testFoldersStayEvenlySpaced() throws {
        let names = ["Wishlist", "Television", "Journeys", "Reading", "Projects", "Learning", "Recipes", "Ledger", "Models", "Garage", "Music", "Health"]
        func tab(_ t: String) -> [String: Any] { ["type": "tab", "title": t, "url": "https://\(t.lowercased().replacingOccurrences(of: " ", with: "-")).example.com/"] }
        func folder(_ n: String, _ tabs: [String]) -> [String: Any] { ["type": "folder", "name": n, "children": tabs.map(tab)] }
        // In larger text, as the owner has it.
        try launch("even", open: [tabs[0]], atTheSide: unfolded, arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"]) { json in
            var spaces = json["spaces"] as! [[String: Any]]
            // Rows of tiles above, as the owner has them, whose cells the folders' rows can come to use.
            spaces[0]["tree"] = (1...20).map { tab("Tile \($0)") }
            spaces[0]["kept"] = [folder("Mine", (1...30).map { "Inside \($0)" })] + names.map { folder($0, ["\($0) page"]) }
            json["spaces"] = spaces
        }
        if !unfolded { stand(wide: false) }
        settle(1.5)
        openTabs()
        wait(row("Mine"))
        settle(0.8)
        let list = app.collectionViews.firstMatch.frame
        func spacing(_ when: String) {
            // Clear of the controls that float over the end of the list.
            let ys = names.map { row($0) }.filter { $0.exists && $0.frame.minY > list.minY && $0.frame.maxY < list.maxY - 90 }.map(\.frame.minY)
            let gaps = zip(ys.dropFirst(), ys).map { $0 - $1 }
            print("GAPS \(when): \(gaps)")
            check(gaps.allSatisfy { abs($0 - (gaps.first ?? 0)) < 1.5 }, "the folders aren’t evenly spaced \(when): \(gaps)")
        }
        func scroll(_ dy: CGFloat) {
            drag(point(list.midX, list.midY + dy / 2), point(list.midX, list.midY - dy / 2), speed: 400, hold: 0.2)
            settle()
        }
        spacing("at first")
        for (i, dy) in [CGFloat(60), 600].enumerated() {
            row("Mine").tap()
            until("the folder didn’t open") { self.row("Inside 1").exists }
            settle()
            // Down the long folder, and back up as far as the folder's name.
            for _ in 0..<(i == 0 ? 1 : 3) { scroll(dy) }
            for _ in 0..<8 where !row("Mine").exists || row("Mine").frame.minY < list.minY + 20 { scroll(-80) }
            shot("folders-scrolled-\(i)")
            row("Mine").tap()
            until("the folder didn’t close") { !self.row("Inside 1").exists }
            settle()
            shot("folders-closed-\(i)")
            spacing("after it closed (\(i))")
            scroll(120)
            spacing("scrolled after it closed (\(i))")
            scroll(-400)
        }
    }

    /// A folder's own row is as good as blank space for a swipe, but the tabs in it keep theirs, and a tap still folds it.
    func testSpaceSwipesOnFolders() throws {
        try start("folders", open: [tabs[0]])
        let w = min(130, app.collectionViews.firstMatch.frame.width * 0.5)
        func swipe(_ a: XCUICoordinate, _ dx: CGFloat) { drag(a, a.withOffset(CGVector(dx: dx, dy: 0)), speed: 1200); settle(0.9) }
        let folder = row("Trips"), inside = row("Lisbon"), x = app.collectionViews.firstMatch.frame.midX, spot = point(x, folder.frame.midY)
        swipe(spot, -w)
        until("left on the folder didn’t go to Work") { self.currentSpace == "Work" }
        swipe(todayLine.middle, w)
        until("it didn’t go back") { self.currentSpace == "Personal" }
        swipe(spot, w)
        until("right on the folder didn’t go to Mobile") { self.currentSpace == "Mobile" }
        check(sidebarShown || sheetOpen, "the list went away")
        swipe(todayLine.middle, -w)
        until("it didn’t come back") { self.currentSpace == "Personal" }
        check(!inside.exists, "a swipe opened the folder")
        folder.tap()
        until("a tap didn’t open the folder") { inside.exists && inside.isHittable }
        settle()
        shot("folder-open")
        // Nothing to close or keep on a saved tab that isn't open, but the swipe is still the tab's.
        for dx in [-w, w] {
            swipe(point(x, inside.frame.midY), dx)
            XCTAssertEqual(currentSpace, "Personal", "a swipe on a tab in the folder changed the space")
        }
        check(sheetOpen || sidebarShown, "a swipe on a tab in the folder put the list away")
        folder.tap()
        until("a tap didn’t close the folder") { !inside.exists }

        try launch("folders-off", synced: false, open: tabs, settings: "mobile: {space_swipe_on_folders: false}")
        settle(1.5)
        openTabs()
        guard row("Trips").exists else { return }
        swipe(point(x, row("Trips").frame.midY), -w)
        XCTAssertEqual(currentSpace, "Personal", "the setting doesn’t switch it off")
    }

    func testSpaceSwipesAnywhere() throws {
        try launch("anywhere", synced: false, open: tabs, settings: "mobile: {space_swipe: anywhere}")
        settle(1.5)
        openTabs()
        wait(todayLine)
        settle(0.8)
        let a = todayLine.middle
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
        if sidebarShown || env["DEVICE"]?.hasPrefix("open") == true { for _ in 0..<3 { point(f.midX, f.midY).tap() } } else { taps(CGPoint(x: f.midX, y: f.midY), times: 3) }
        until("three taps didn’t close three tabs") { !self.row("alpha").exists && !self.row("bravo").exists && !self.row("charlie").exists }
        check(row("delta").exists && !app.textFields["address"].exists && (sidebarShown || sheetOpen), "the taps did something else too")
        settle(2)
        shot("closed-three")
        // Only the sheet at the bottom is as tall as what's in it.
        // A closed iPhone Duo's has reached its limit with four tabs, so it shrinks by less.
        let lower = row("New Tab").frame.minY - before
        if sheetOpen { check(lower > 60, "the sheet kept its height: \(lower)") }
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
        let today = todayLine, r = row("alpha").frame, right = app.buttons["Close alpha.example.com"].frame.maxX
        func go(_ name: String, from x: CGFloat, by dx: CGFloat, speed: XCUIGestureVelocity, hold: Double) {
            let a = point(x, still(name).midY)
            drag(a, a.withOffset(CGVector(dx: dx, dy: 0)), speed: speed, hold: hold)
            settle(0.7)
        }
        // Near the left edge there can be little way to the left; near the right one, little to the right. A finger may go on
        // past the list, up to the edge of the screen.
        go("alpha", from: r.minX + 70, by: -min(175, r.minX + 62), speed: 400, hold: 0.2)
        until("a swipe from near the left edge didn’t close it") { !self.row("alpha").exists }
        go("bravo", from: right - 60, by: min(175, window.width - right + 52), speed: 400, hold: 0.2)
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
        let shown = app.buttons["swipe-keep"], far = past, today = todayLine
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
        try launch("swipe-tile", open: ["https://alpha.example.com/"], space: "Mobile", settings: withTiles)
        settle(1.5)
        openTabs()
        wait(row("alpha"))
        settle(0.8)
        slide("alpha", past)
        until("it isn’t a tile") { self.row("alpha").exists && self.row("alpha").frame.width < 150 }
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
            XCTAssertEqual(bar.frame.midX, window.width / 2, accuracy: 1)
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
        let back = bar.buttons["Back"]
        check(back.exists && !back.isEnabled && back.frame.width > 39.9 && back.frame.minX > reload.frame.maxX - 1, "Back isn’t there, dimmed: \(back.frame)")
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

        try launch("reload-off", synced: false, open: [page], settings: "mobile: {bar: {reload_button: false, space_button: true, back_button: when_useful}}\nspaces: [{name: Personal}, {name: Work}]")
        wait(time, 40)
        settle()
        try bottom()
        check(bar.buttons["\(currentSpace) space"].exists && !bar.buttons["Reload"].exists && !bar.buttons["Back"].exists, "the settings don’t bring the space’s icon back")
        shot("bar-space-button")
    }

    /// The mark on the space you're in: first, in the middle and last.
    func testSpaceMark() throws {
        try launch("mark", space: "Mobile")
        settle(1.5)
        if !strip { openTabs() }
        // One after another: only the space's neighbours show beside it.
        for name in ["Mobile", "Personal", "Work", "Garden", "Reading"] {
            let b = (strip ? bar : app.descendants(matching: .any)["spaces"].firstMatch).buttons[name].firstMatch
            guard b.exists else { continue }
            b.tap()
            until("\(name) isn’t marked") { b.isSelected }
            settle(0.7)
            shot("mark-" + name)
        }
    }

    /// At most three spaces show under the tabs, with the one you're in among them, and no button for private tabs.
    func testThreeSpaces() throws {
        try start("three")
        let row = app.descendants(matching: .any)["spaces"].firstMatch, all = ["Mobile", "Personal", "Work", "Garden", "Reading"]
        func seen() -> [String] { let r = row.frame.insetBy(dx: -2, dy: -2); return all.filter { let b = row.buttons[$0]; return b.exists && r.contains(b.frame) } }
        check(!app.buttons["Private tabs"].exists, "the button for private tabs is still there")
        for (name, want) in [("Personal", ["Mobile", "Personal", "Work"]), ("Work", ["Personal", "Work", "Garden"]), ("Garden", ["Work", "Garden", "Reading"]), ("Reading", ["Work", "Garden", "Reading"])] {
            if currentSpace != name { row.buttons[name].tap() }
            until("\(name) didn’t open") { self.currentSpace == name }
            settle(0.8)
            XCTAssertEqual(seen(), want, "in \(name)")
        }
        shot("three-spaces")
        self.row("New Tab").press(forDuration: 0.9)
        wait(app.buttons["New Private Tab"])
        app.buttons["New Private Tab"].tap()
        wait(app.textFields["address"])
        XCTAssertEqual(currentSpace, "Private")
    }

    /// Only a line stands above today's tabs. Hold it to close them all.
    func testTodayIsALine() throws {
        try start("line")
        // VoiceOver still calls the line Today.
        check(app.staticTexts.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Today", "today-line")).count == 0 && !app.buttons["Close today’s tabs"].exists, "the words are still there")
        XCTAssertEqual(app.staticTexts["Personal"].exists, !sidebarShown, "the space’s name is in the sheet and not in the sidebar")
        check(todayLine.frame.height < 34, "the line takes \(todayLine.frame.height) points")
        clearToday()
        until("today’s tabs are still open") { !self.row("alpha").exists && !self.row("charlie").exists }
        check(row("Swift").exists, "it closed a kept tab too")
        app.buttons["Undo"].tap()
        until("Undo didn’t bring them back") { self.row("alpha").exists }
    }

    /// What you get on every device: no sidebar and no button for one, the bar at the bottom, and the tab list under a swipe up on it.
    func testOneLayoutEverywhere() throws {
        try launch("everywhere", open: [linkPage] + tabs)
        settle(2)
        addTeardownBlock { @MainActor in self.turn("portrait") }
        var seen: [CGSize] = []
        for pose in ["landscape-left", "portrait"] {
            turn(pose)
            // Turned this way, a closed iPhone Duo has its clock at the left, and the low sheet comes up beside it.
            let w = window, clock: CGFloat = folded && w.width > w.height ? 84 : 0, free = CGRect(x: clock, y: 0, width: w.width - clock, height: w.height), name = w.width > w.height ? "wide" : "upright"
            // An open one has its own layout then: testUnfoldedSideways.
            guard !seen.contains(w.size), !(unfolded && w.width > w.height) else { continue }
            seen.append(w.size)
            check(!toggle.exists && !app.otherElements["sidebar"].exists, "\(name): there is a sidebar")
            check(bar.exists && !strip && bar.frame.minY > w.height - 110 && abs(bar.frame.midX - w.midX) < 1, "\(name): the bar isn’t in the middle at the bottom: \(bar.frame)")
            shot("everywhere-\(name)")
            let b = bar.middle
            drag(b, b.withOffset(CGVector(dx: 0, dy: -40)), speed: 200, hold: 0.5)
            settle()
            check(!sheetOpen, "\(name): a small pull that stops should go back")
            // Past half of the sheet's height, as in testSheetFollowsTheFinger.
            drag(b, b.withOffset(CGVector(dx: 0, dy: -300)), speed: 300, hold: 0.4)
            until("\(name): a swipe up on the bar didn’t bring the tabs") { self.sheetOpen }
            settle()
            let sheet = app.descendants(matching: .any)["sheet"].firstMatch
            shot("everywhere-\(name)-tabs")
            print("EVERYWHERE \(name) window \(w) bar \(bar.frame) sheet \(sheet.frame)")
            check(sheet.frame.minY > (folded && clock == 0 ? 150 : 60) && sheet.frame.maxY >= w.height - 1 && sheet.frame.minX >= free.minX - 1 && sheet.frame.maxX <= free.maxX + 1, "\(name): the sheet isn’t at the bottom, clear of the clock: \(sheet.frame)")
            XCTAssertEqual(sheet.frame.midX, free.midX, accuracy: 1, "\(name): the sheet isn’t in the middle")
            for b in [sheet.buttons["Settings"], sheet.buttons["New tab"]] { check(b.exists && sheet.frame.contains(b.frame), "\(name): not in the sheet: \(b)") }
            app.buttons["close-tabs"].firstMatch.at(0.3, 0.1).tap()
            until("\(name): a tap above the tabs didn’t put them away") { !self.sheetOpen }
            settle()
            drag(b, b.withOffset(CGVector(dx: 0, dy: -90)), speed: 1800, hold: 0)
            until("\(name): a flick up on the bar didn’t bring the tabs") { self.sheetOpen }
            settle()
            app.buttons["close-tabs"].firstMatch.at(0.3, 0.1).tap()
            until("\(name): a tap above the tabs didn’t put them away") { !self.sheetOpen }
            settle()
            app.buttons["tabs"].tap()
            until("\(name): the tab count didn’t bring the tabs") { self.sheetOpen }
            settle()
            app.buttons["close-tabs"].firstMatch.at(0.3, 0.1).tap()
            settle()
        }
    }

    /// A closed iPhone Duo: pages have the whole screen, also under the clock, which goes while you scroll down.
    func testFoldedFullScreen() throws {
        guard folded else { throw XCTSkip("only a closed iPhone Duo") }
        try launch("folded", open: [coverPage])
        let web = app.webViews.firstMatch, wide = app.webViews.buttons["Wide"]
        wait(wide, 40)
        settle(1.5)
        shot("folded")
        XCTAssertEqual(web.frame.size, window.size)
        check(wide.frame.minX < 1 && wide.frame.maxX > window.width - 1 && wide.frame.minY < 1, "the page doesn’t have the whole screen: \(wide.frame)")
        let plate = app.descendants(matching: .any)["clock-plate"].firstMatch
        check(plate.exists && plate.frame.height > plate.frame.width, "no glass up the side behind the clock: \(plate.exists ? plate.frame : .zero)")
        let at = bar.frame.minY
        web.swipeUp()
        settle(1.5)
        shot("folded-scrolled")
        check(!bar.isHittable || bar.frame.minY > at + 40, "the bar stayed")
        web.swipeDown(velocity: .slow)
        settle(1.5)
        openTabs()
        let sheet = app.descendants(matching: .any)["sheet"].firstMatch
        shot("folded-tabs")
        check(sheet.frame.minY > 150 && sheet.frame.width > window.width - 1, "the sheet isn’t below the clock: \(sheet.frame)")
        let close = app.buttons["close-tab"].firstMatch.frame
        check(close.maxX > window.width - 40, "the list is narrower than its sheet: \(close)")
        try launch("folded-light", synced: false, open: [linkPage])
        wait(app.webViews.links.firstMatch, 40)
        settle(1.5)
        shot("folded-light")
        let bright = "data:text/html," + ("<meta name=viewport content='width=device-width'><meta name=theme-color content='#fce94a'><body style='margin:0;font:28px system-ui;background:#02020f;color:#fff'>" + String(repeating: "<p style='margin:24px'>Words to read. Words to read.</p>", count: 40)).addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        try launch("folded-bright", synced: false, open: [bright])
        wait(app.webViews.staticTexts.firstMatch, 40)
        settle(1.5)
        shot("folded-bright")
        // The clock's time is only there to see, so its plate says whether it's gone.
        let button = "data:text/html," + "<meta name=viewport content='width=device-width'><body style='margin:0;font:28px system-ui;background:#fff'><button onclick='this.remove();document.title=1;document.body.append(\"Tapped\")' style='position:fixed;top:84px;right:12px;width:48px;height:48px'>=</button><p style='padding:200px 24px'>A page with a menu".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        for hides in [true, false] {
            try launch("folded-button-\(hides)", synced: false, open: [button], settings: "mobile: {clock_hides_for_buttons: \(hides)}")
            wait(app.webViews.buttons.firstMatch, 40)
            settle(3)
            shot("folded-button-\(hides ? "hides" : "stays")")
            // The clock keeps the taps on it for itself.
            guard hides else { continue }
            app.webViews.buttons.firstMatch.tap()
            until("the button under the clock can’t be tapped") { self.app.webViews.staticTexts["Tapped"].exists }
            settle(5)
            shot("folded-button-gone")
        }
        try launch("folded-start", space: nil)
        settle(2)
        shot("folded-start")
        try launch("folded-off", synced: false, open: [coverPage], settings: "mobile: {folded_full_screen: false}")
        wait(wide, 40)
        settle(1.5)
        shot("folded-off")
        XCTAssertEqual(wide.frame.maxX, window.width - 84, accuracy: 1, "the setting doesn’t keep the strip free")
    }

    /// An open iPhone Duo held sideways: the controls at the side, a sidebar that a swipe brings and puts away, and pages at full height.
    /// Upright it has the bar at the bottom.
    func testUnfoldedSideways() throws {
        guard unfolded else { throw XCTSkip("only an open iPhone Duo") }
        try launch("unfolded", open: [coverPage])
        stand(wide: true)
        let web = app.webViews.firstMatch, wide = app.webViews.buttons["Wide"]
        wait(wide, 40)
        settle(1.5)
        shot("unfolded")
        check(strip && bar.frame.minX > window.width - 85 && toggle.exists && !sidebarShown, "the controls aren’t at the side, or the sidebar is out: \(bar.frame)")
        XCTAssertEqual(web.frame.size, window.size)
        check(wide.frame.minY < 1, "a band above the page: \(wide.frame)")
        let y = window.height * 0.6
        // From the controls, from the spaces' icons, and from the page's own edge.
        for (name, x, y) in [("controls", bar.frame.midX, stripControl.frame.midY), ("icons", bar.frame.midX, stripSpaces.frame.midY), ("page", window.width - 92, y)] {
            drag(point(x, y), point(x - 200, y), speed: 700, hold: 0.1)
            until("\(name): a swipe didn’t bring the sidebar") { self.sidebarShown }
            settle()
            if name == "controls" {
                shot("unfolded-sidebar")
                let s = app.otherElements["sidebar"].frame
                check(s.minX >= web.frame.maxX - 2 && wide.frame.minY < 1 && web.frame.height == window.height, "the sidebar isn’t beside the page: \(s), \(web.frame)")
            }
            let edge = web.frame.maxX - 4
            drag(point(edge, y), point(edge + 200, y), speed: 700, hold: 0.1)
            until("\(name): a swipe didn’t put the sidebar away") { !self.sidebarShown }
            settle()
        }
        let space = currentSpace, icons = stripSpaces.frame
        // Short flicks, on the icons and in the gap above them: there are only 50 points to the edge of the screen.
        for (name, x, y) in [("icon", icons.midX, icons.midY), ("gap", icons.midX, icons.minY - 9), ("beside", window.width - 6, icons.midY)] {
            drag(point(x, y), point(x - 60, y), speed: 900, hold: 0)
            until("\(name): a flick didn’t bring the sidebar") { self.sidebarShown }
            settle()
            drag(point(name == "beside" ? icons.minX + 2 : x, y), point(window.width - 2, y), speed: 300, hold: 0)
            until("\(name): a short swipe out didn’t put the sidebar away") { !self.sidebarShown }
            settle()
        }
        toggle.tap()
        until("the button didn’t bring the sidebar") { self.sidebarShown }
        settle()
        let side = app.otherElements["sidebar"].frame
        let close = app.buttons["close-tab"].firstMatch.frame
        print("SIDEBAR \(side) controls \(bar.frame) page \(web.frame) close \(close)")
        // A tab keeps its own swipes.
        let tab = app.buttons["close-tab"].firstMatch.frame
        drag(point(side.minX + 50, tab.midY), point(side.minX + 95, tab.midY), speed: 200, hold: 0.4)
        settle()
        check(sidebarShown, "a swipe on a tab moved the sidebar")
        shot("unfolded-tab-swipe")
        drag(point(bar.frame.midX, stripSpaces.frame.midY), point(bar.frame.midX, stripSpaces.frame.midY - 130), speed: 900, hold: 0)
        until("up on the controls didn’t change space") { self.currentSpace != space }
        settle()
        toggle.tap()
        settle()
        stand(wide: false)
        shot("unfolded-upright")
        check(!toggle.exists && !strip && bar.frame.minY > window.height - 110, "upright, the bar isn’t at the bottom: \(bar.frame)")
        stand(wide: true)
        check(strip && toggle.exists, "turned back, the controls aren’t at the side: \(bar.frame)")
        try launch("unfolded-off", synced: false, open: [linkPage], settings: "mobile: {unfolded_sideways: as_upright}")
        settle(2)
        check(!toggle.exists && !strip && bar.frame.minY > window.height - 110, "the setting doesn’t bring the bar back: \(bar.frame)")
    }

    /// Blank space in the sidebar next to the controls changes space, and off the first space it puts the sidebar away.
    func testUnfoldedBlankSwipes() throws {
        guard unfolded else { throw XCTSkip("only an open iPhone Duo") }
        let spaces = "spaces: [{name: Personal}, {name: Work}]"
        /// From the middle of the sidebar's empty part, `by` points to the right.
        func swipe(_ by: CGFloat, speed: XCUIGestureVelocity = 900, hold: Double = 0) {
            let s = app.otherElements["sidebar"].frame, y = window.height - 60
            drag(point(s.midX - by / 2, y), point(s.midX + by / 2, y), speed: speed, hold: hold)
            settle()
        }
        func expect(_ what: String, _ space: String, shown: Bool = true) {
            until("\(what): in \(currentSpace), the sidebar is \(sidebarShown ? "out" : "away")") { self.currentSpace == space && self.sidebarShown == shown }
        }
        try launch("blank", synced: false, open: tabs, settings: spaces)
        stand(wide: true)
        settle(1.5)
        toggle.tap()
        settle()
        expect("at first", "Personal")
        swipe(140); expect("back from the second space", "Mobile")
        shot("blank-mobile")
        swipe(40, speed: 200, hold: 0.4); expect("a small pull in the first space", "Mobile")
        swipe(-140); expect("on from the first space", "Personal")
        swipe(-140); expect("on from the second space", "Work")
        swipe(-140); expect("past the last space", "Work")
        swipe(140); expect("back from the last space", "Personal")
        swipe(140); expect("back to the first space", "Mobile")
        swipe(70); expect("a flick off the first space", "Mobile", shown: false)
        // The controls bring it from any space, as before.
        drag(point(bar.frame.midX, stripSpaces.frame.midY), point(bar.frame.midX - 60, stripSpaces.frame.midY), speed: 900, hold: 0)
        settle()
        expect("a flick on the icons", "Mobile")
        try launch("blank-sidebar", synced: false, open: tabs, settings: "mobile: {unfolded_blank_swipe: sidebar}\n" + spaces)
        stand(wide: true)
        settle(1.5)
        toggle.tap()
        settle()
        swipe(-140); expect("with the setting, towards the page", "Personal")
        swipe(70); expect("with the setting, a flick", "Personal", shown: false)
    }

    /// An open iPhone Duo held upright: no band above the page, whatever color it asks for, and the clock floats. It goes for a button under it.
    func testUnfoldedFullScreen() throws {
        guard unfolded else { throw XCTSkip("only an open iPhone Duo") }
        func page(_ right: Int) -> String {
            "data:text/html," + ("<meta name=viewport content='width=device-width'><meta name=theme-color content='#fce94a'><body style='margin:0;font:28px system-ui;background:#02020f;color:#fff'><h1 style='margin:0;padding:20px 24px'>Dark header</h1><button onclick='this.remove();document.body.append(\"Tapped\")' style='position:absolute;top:16px;right:\(right)px;width:48px;height:48px;background:#7fc'>=</button>" + String(repeating: "<p style='margin:24px'>Words to read. Words to read. Words to read.</p>", count: 60)).addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        }
        addTeardownBlock { @MainActor in self.stand(wide: true) }
        try launch("full", synced: false, open: [page(300)], settings: "spaces: [{name: Personal, theme: rose}]")
        let web = app.webViews.firstMatch, title = app.webViews.staticTexts["Dark header"], plate = app.descendants(matching: .any)["clock-plate"].firstMatch
        wait(title, 40)
        stand(wide: true)
        shot("full-wide")
        toggle.tap()
        settle()
        shot("full-wide-sidebar")
        toggle.tap()
        settle()
        stand(wide: false)
        settle(3)
        shot("full")
        print("FULL title \(title.frame) plate \(plate.exists ? plate.frame : .zero) page \(web.frame) bar \(bar.frame)")
        XCTAssertEqual(web.frame.size, window.size)
        check(title.frame.minY < 40, "a band above the page: \(title.frame)")
        web.swipeUp(velocity: .slow)
        settle(1.5)
        shot("full-scrolled")
        web.swipeDown(velocity: .slow)
        settle(1.5)
        openTabs()
        shot("full-tabs")
        try launch("full-button", synced: false, open: [page(30)], settings: "spaces: [{name: Personal, theme: rose}]")
        stand(wide: false)
        wait(title, 40)
        settle(3)
        shot("full-button")
        app.webViews.buttons.firstMatch.tap()
        until("the button under the clock can’t be tapped") { self.app.webViews.staticTexts["Tapped"].exists }
        settle(5)
        shot("full-button-gone")
        try launch("full-mobile", space: nil)
        stand(wide: false)
        settle(2)
        shot("full-mobile")
        try launch("full-off", synced: false, open: [page(30)], settings: "mobile: {unfolded_full_screen: false}")
        stand(wide: false)
        wait(title, 40)
        settle(2)
        check(title.frame.minY > 80, "the setting doesn’t bring the band back: \(title.frame)")
    }

    /// With room for the sidebar, it's the only tab list: a swipe up on the bar and the tab count bring it too.
    func testOneTabListWhenWide() throws {
        try launch("one-list", open: tabs, atTheSide: true)
        settle(1.5)
        guard toggle.exists else { throw XCTSkip("no room for a sidebar") }
        showBar()
        guard !strip else { throw XCTSkip("the controls are at the side") }
        app.buttons["tabs"].tap()
        until("the tab count didn’t bring the sidebar") { self.sidebarShown }
        settle()
        check(!sheetOpen && !bar.exists, "the sheet came too")
        shot("list-sidebar")
        showBar()
        let b = bar.middle
        drag(b, b.withOffset(CGVector(dx: 0, dy: -40)), speed: 200, hold: 0.5)
        settle()
        check(!sidebarShown && !sheetOpen && bar.isHittable, "a small pull that stops should go back")
        drag(b, b.withOffset(CGVector(dx: 0, dy: -200)), speed: 500, hold: 0.2)
        until("pulling the bar up didn’t bring the sidebar") { self.sidebarShown }
        settle()
        check(!sheetOpen && !app.textFields["address"].exists, "the pull did something else too")
        showBar()
        drag(b, b.withOffset(CGVector(dx: 0, dy: -90)), speed: 1800, hold: 0)
        until("a flick didn’t bring the sidebar") { self.sidebarShown }

        try launch("one-list-off", synced: false, open: tabs, settings: "mobile: {hidden_sidebar_opens: sheet}", atTheSide: true)
        settle(1.5)
        showBar()
        app.buttons["tabs"].tap()
        until("the setting doesn’t bring the sheet back") { self.sheetOpen && !self.sidebarShown }
    }

    /// The curve where the page meets the sidebar, and Liquid Glass: pictures to look at.
    func testSidebarCurveAndGlass() throws {
        for (name, page) in [("curve", linkPage), ("glass", coverPage), ("glass-white", linkPage)] {
            try launch(name, synced: false, open: [page], settings: "mobile: {sidebar: shown}\nliquid_glass: \(name != "curve")\nspaces: [{name: Personal, theme: rose}, {name: Work, theme: sand}]")
            settle(2.5)
            if toggle.exists {
                if !sidebarShown { toggle.tap(); settle() }
                check(sidebarShown, "no sidebar")
                shot("\(name)-sidebar")
                app.buttons["Work"].firstMatch.tap()
                settle(1.5)
                shot("\(name)-sidebar-light")
            } else {
                shot("\(name)-bar")
                openTabs()
                settle(0.8)
                shot("\(name)-sheet")
                app.buttons["close-tabs"].firstMatch.at(0.3, 0.1).tap()
                settle()
                app.buttons["search"].firstMatch.tap()
                settle(1.2)
                shot("\(name)-search")
            }
        }
    }

    /// A closed iPhone Duo: the list comes up from the bottom, next to the controls.
    func testSheetBesideTheStrip() throws {
        try launch("beside-strip", open: tabs, atTheSide: true)
        settle(1.5)
        guard strip, !toggle.exists else { throw XCTSkip("only a closed iPhone Duo") }
        openTabs()
        settle(0.8)
        let w = window, sheet = app.descendants(matching: .any)["sheet"].firstMatch
        shot("list-sheet")
        check(sheet.frame.minY > 80 && sheet.frame.maxX <= w.width - 80 && sheet.frame.maxY >= w.height - 1, "the sheet isn’t at the bottom next to the controls: \(sheet.frame)")
        for b in [sheet.buttons["Settings"], sheet.buttons["New tab"]] { check(b.frame.minY > w.height - 110 && b.frame.maxX < w.width - 84, "not in the sheet’s last row: \(b.frame)") }
        close()
        try launch("beside-strip-off", synced: false, open: tabs, settings: "mobile: {tab_list_from: side}", atTheSide: true)
        settle(1.5)
        openTabs()
        settle(0.8)
        check(sheet.frame.minY < 1 && sheet.frame.height >= w.height - 1, "the setting doesn’t bring the old place back: \(sheet.frame)")
    }

    func testStripHasTheControls() throws {
        try launch("strip", synced: false, open: [linkPage], settings: "mobile: {clock_in_sidebar: false}\nspaces: [{name: Personal}, {name: Work}]", atTheSide: true)
        wait(app.webViews.links.firstMatch, 40)
        settle()
        guard strip else { throw XCTSkip("only an iPhone Duo has a strip") }
        for shown in toggle.exists ? [true, false] : [false] {
            if toggle.exists, sidebarShown != shown { toggle.tap(); settle() }
            let wanted = [bar.buttons["Back"], bar.buttons["Reload"], bar.buttons["save-page"], stripControl, bar.buttons["Work"], toggle.exists ? toggle : bar.buttons["tabs"]]
            for b in wanted { check(b.exists && b.frame.minX > window.width - 84 && b.frame.height >= 38, "not in the strip: \(b)") }
            if toggle.exists && bar.buttons["New tab"].exists {
                XCTAssertFalse(bar.buttons["search"].exists)
                XCTAssertLessThan(bar.buttons["New tab"].frame.midY, bar.buttons["Settings"].frame.midY)
                XCTAssertLessThan(bar.buttons["Settings"].frame.midY, toggle.frame.midY)
            }
            let all = wanted.map(\.frame)
            for (i, a) in all.enumerated() { for b in all[(i + 1)...] { check(!a.insetBy(dx: 1, dy: 1).intersects(b.insetBy(dx: 1, dy: 1)), "controls overlap: \(a) \(b)") } }
        }
        // Below the clock the whole strip is the app's, next to the buttons as well.
        let edge = point(window.width - 5, bar.buttons["Reload"].frame.midY)
        drag(edge, edge.withOffset(CGVector(dx: 0, dy: -130)), speed: 900)
        until("a swipe at the very edge didn’t change space") { self.currentSpace == "Work" }
    }

    private var stripSpaces: XCUIElement { app.descendants(matching: .any)["strip-spaces"].firstMatch }

    /// The clock and its marks are the system's: with any number of spaces and any size of text, the strip starts below them.
    func testStripStaysClearOfTheClock() throws {
        func top() -> CGFloat {
            wait(bar.buttons["Back"])
            settle()
            let end = bar.buttons["tabs"].frame.maxY
            check(end < window.height - 6, "the strip ends at \(end)")
            return bar.buttons["Back"].frame.minY
        }
        try launch("clear", open: [linkPage], atTheSide: true)
        settle(2)
        guard strip, !toggle.exists else { throw XCTSkip("only a closed iPhone Duo") }
        let five = top()
        shot("strip-five")
        // The marks end at 149 points in the simulator.
        check(five > 154, "Back starts at \(five), on the clock’s marks")
        let names = ["Mobile", "Personal", "Work", "Garden", "Reading"], group = stripSpaces
        func seen() -> [String] { let r = group.frame.insetBy(dx: -2, dy: -2); return names.filter { let b = group.buttons[$0]; return b.exists && r.contains(b.frame) } }
        XCTAssertEqual(seen(), ["Mobile", "Personal", "Work"])
        // Up and down scrolls the icons and changes nothing else.
        drag(group.at(0.5, 0.8), group.at(0.5, 0.2), speed: 400, hold: 0.2)
        settle()
        check(seen().contains("Garden") && currentSpace == "Personal" && !sheetOpen, "it shows \(seen()) in \(currentSpace)")
        shot("strip-scrolled")
        group.buttons["Garden"].tap()
        until("a tap didn’t go to Garden") { self.currentSpace == "Garden" }
        settle()
        check(seen().contains("Garden"), "Garden isn’t in view: \(seen())")
        let spaces = "spaces: [" + (1...9).map { "{name: Space\($0)}" }.joined(separator: ", ") + "]"
        try launch("clear-9", synced: false, open: [linkPage], space: "Space5", settings: "mobile: {space_icons: 0}\n" + spaces, atTheSide: true)
        XCTAssertEqual(top(), five, accuracy: 1, "nine spaces, as many as fit")
        shot("strip-nine")
        try launch("clear-big", open: [linkPage], atTheSide: true, arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        XCTAssertEqual(top(), five, accuracy: 1, "the largest text")
    }

    /// Sideways on the spaces' icons, or right next to them, changes space. Next to the other buttons it still brings the list.
    func testStripSwipesSideways() throws {
        try launch("strip-sideways", open: tabs, atTheSide: true)
        settle(1.5)
        guard strip, !toggle.exists else { throw XCTSkip("only a closed iPhone Duo") }
        let f = stripSpaces.frame
        func swipe(_ x: CGFloat, _ by: CGFloat, _ y: CGFloat = f.midY) { drag(point(x, y), point(x + by, y), speed: 700, hold: 0) }
        swipe(f.midX, -70)
        until("left on an icon didn’t go to Work") { self.currentSpace == "Work" }
        settle()
        swipe(f.minX - 5, 50)
        until("right beside the icons didn’t go back to Personal") { self.currentSpace == "Personal" }
        settle()
        swipe(f.midX, 36)
        until("right didn’t go to Mobile") { self.currentSpace == "Mobile" }
        check(!sheetOpen, "it brought the list")
        settle()
        swipe(f.midX, -110, bar.buttons["search"].frame.midY)
        until("a swipe on the other buttons didn’t bring the list") { self.sheetOpen }
    }

    /// In the first space, a swipe on blank space towards the side with no space puts the list away; in another one it changes space.
    func testSwipeOffTheFirstSpace() throws {
        for place in ["bottom", "side"] {
            try launch("off-\(place)", synced: false, open: tabs, settings: "mobile: {tab_list_from: \(place)}", atTheSide: place == "side")
            settle(1.5)
            guard !toggle.exists else { throw XCTSkip("the sidebar stays") }
            if place == "side", !strip { continue }
            openTabs()
            settle(0.8)
            let sheet = app.descendants(matching: .any)["sheet"].firstMatch, right = strip ? window.width - 84 : window.width
            if place == "side" { shot("list-side") }
            // Below the tabs at the side, on the line above them in the sheet.
            func blank(_ by: CGFloat, speed: XCUIGestureVelocity = 900) {
                let y = place == "side" ? window.height - 120 : todayLine.frame.midY, x = by > 0 ? right * 0.4 : right * 0.7
                drag(point(x, y), point(x + by, y), speed: speed, hold: 0)
            }
            blank(140)
            until("\(place): it didn’t change space") { self.currentSpace == "Mobile" }
            settle()
            check(sheetOpen, "\(place): the list went away in the second space")
            shot("list-first-\(place)")
            blank(40, speed: 200)
            settle()
            check(sheetOpen, "\(place): a small slow swipe put the list away")
            blank(80)
            until("\(place): a flick in the first space didn’t put the list away") { !self.sheetOpen }
            check(currentSpace == "Mobile", "\(place): it changed space too")
        }
    }

    /// An open iPhone Duo: the clock is in the sidebar's top row with Back and Forward, and pages have the rest.
    func testClockInTheSidebar() throws {
        try launch("clock", open: [linkPage], atTheSide: true)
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
            let all = ["Back", "Forward", "Reload", "Settings"].map { side.buttons[$0].frame }, address = side.buttons["search-sidebar"].frame
            print("CLOCKROW \(name) window \(w) sidebar \(side.frame) web \(web.frame) buttons \(all)")
            for (i, a) in all.enumerated() {
                check(a.width > (name == "wide" ? 35.9 : 43.9) && a.height > 43.9 && side.frame.insetBy(dx: -1, dy: -1).contains(a), "\(name): a button is too small or outside: \(a)")
                // The clock and its mark stand at the right end of the first row.
                check(a.minY >= 70 || a.maxX <= w.width - 120, "\(name): a button is under the clock: \(a)")
                for b in all[(i + 1)...] { check(!a.insetBy(dx: 1, dy: 1).intersects(b.insetBy(dx: 1, dy: 1)), "\(name): buttons overlap") }
            }
            check(all[0].minY < 70 && abs(all[0].midY - all[1].midY) < 1, "\(name): Back and Forward aren’t next to the clock: \(all)")
            // Held upright, the sidebar is too narrow for a third button next to the clock.
            check(abs(all[2].midY - (name == "wide" ? all[0] : address).midY) < 1, "\(name): Reload is in the wrong row: \(all)")
            check(abs(all[3].midY - address.midY) < 1 && all[3].minX > address.maxX - 1, "\(name): the gear isn’t next to the address: \(all[3]), \(address)")
            check(!side.buttons["save-page"].exists && !side.staticTexts["Personal"].exists, "\(name): something is still at the top")
            if name == "wide" { check(w.width - web.frame.width < w.width * 0.285, "the sidebar takes \(w.width - web.frame.width) points") }
            let link = app.webViews.links.firstMatch, top = link.frame.minY
            check(abs(web.frame.minY) < 1 && top < 130, "\(name): an empty band above the page: \(top)")
            toggle.tap()
            settle()
            XCTAssertEqual(link.frame.minY, top, accuracy: 1, "\(name): the page moved when the sidebar went")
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
        guard folded || unfolded else { throw XCTSkip("only an iPhone Duo") }
        stand(wide: false)
        addTeardownBlock { @MainActor in self.stand(wide: true) }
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
        guard sheetOpen else { throw XCTSkip("no sheet at the bottom") }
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

    /// An open Duo with the sidebar at the left: the clock stays in the top row on the page's side and floats over the page, and back,
    /// forward and reload stand at the top of the sidebar.
    func testLeftSidebarLeavesTheClockOverThePage() throws {
        guard unfolded else { throw XCTSkip("only an open iPhone Duo") }
        try launch("left", synced: false, open: [linkPage], settings: "mobile: {sidebar_side: left}", atTheSide: true)
        stand(wide: false)
        let web = app.webViews.firstMatch, side = app.otherElements["sidebar"], plate = app.descendants(matching: .any)["clock-plate"].firstMatch
        wait(web.links.firstMatch, 40)
        if !sidebarShown { toggle.tap() }
        settle(2)
        shot("left-sidebar")
        let w = window, back = side.buttons["Back"].frame, reload = side.buttons["Reload"].frame
        print("LEFT window \(w) sidebar \(side.frame) web \(web.frame) plate \(plate.exists ? plate.frame : .zero) back \(back) reload \(reload)")
        check(side.frame.minX < 1 && side.frame.maxX < w.width / 2, "the sidebar isn’t on the left: \(side.frame)")
        check(abs(web.frame.maxX - w.width) < 1 && abs(web.frame.minY) < 1 && abs(web.frame.minX - side.frame.maxX) < 2, "the page doesn’t go on under the clock: \(web.frame)")
        check(plate.exists && web.frame.contains(plate.frame), "the clock doesn’t float over the page")
        check(back.minY < 70 && abs(back.midY - reload.midY) < 1, "back and reload aren’t in the clock’s row: \(back), \(reload)")
        check(!app.buttons["Forward"].exists || side.buttons["Forward"].frame.maxX < side.frame.maxX + 1, "forward is outside the sidebar")
    }

    private func close() {
        app.buttons["close-tabs"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.08)).tap()
        until("the list stayed open") { !self.sheetOpen }
        settle(0.5)
    }
}
