import XCTest

/// Page Tools, the reader, the reading list, history, private tabs and what happens when a page misbehaves.
@MainActor final class PageToolTests: Walk {
    private var site: Site!
    private let phone = "<meta name=viewport content='width=device-width'>"
    private var words: XCUIElementQuery { app.webViews.staticTexts }
    private var window: CGRect { app.windows.firstMatch.frame }

    private func begin(_ extra: String = "", settings: String? = nil, open: [String]? = nil, more: [String: String] = [:]) async throws {
        let long = String(repeating: "The river ran past the mill and on to the sea, as it had for years. ", count: 8)
        let icon = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAMgAAAB4CAIAAAA48Cq8AAAA6klEQVR42u3SQQkAAAwDsUqv9Hkoewai4LikhX8SYCyMhbHAWBgLY4GxMBbGAmNhLIwFxsJYGAuMhbEwFhgLY2EsMBbGwlhgLIyFscBYGAtjgbEwFsYCY2EsjAXGwlgYC4yFsTAWGAtjYSwwFsbCWGAsjIWxwFgYC2OBsTAWxgJjYSyMBcbCWBgLjIWxMBYYC2NhLDAWxsJYYCyMhbHAWBgLY4GxMBbGAmNhLIwFxsJYGAtjqYCxMBbGAmNhLIwFxsJYGAuMhbEwFhgLY2EsMBbGwlhgLIyFscBYGAtjgbEwFsYCY2EsjAWLAyffxXTp5nHzAAAAAElFTkSuQmCC"
        let article = phone + "<title>The Mill</title><body style='font:20px system-ui;background:#fff'><nav>Menu words</nav><article><h1>The Mill</h1><p>\(long)</p><h2>Later on</h2><p>\(long)</p></article>\(extra)"
        site = try await Site(main: article, more: ["/pic": phone + "<title>Pic</title><body><img alt='A teal box' style='display:block;width:300px;height:200px' src=\"\(icon)\"><p>Below the picture</p><a href='/two'><img alt='A linked box' style='display:block;width:300px;height:200px' src=\"\(icon)\"></a>",
                                                   "/nag": phone + "<title>Nag</title><body><button style='font-size:30px' onclick=\"for (let i = 1; i < 9; i++) alert('Message ' + i); document.body.append(Object.assign(document.createElement('p'), { textContent: 'All quiet' }))\">Nag me</button>"].merging(more) { $1 })
        try launch("tools", synced: false, open: (open ?? ["/"]).map { $0.hasPrefix("http") ? $0 : site.address + $0 }, settings: settings)
    }

    private func tools() {
        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1'")).firstMatch.tap()
        wait(app.textFields["address"])
        app.buttons["Tools"].tap()
        wait(app.navigationBars["Page Tools"])
        settle(1)
    }

    func testReaderAndReadingList() async throws {
        try await begin()
        until("the page didn’t open", 40) { self.words["The Mill"].exists }
        tools()
        shot("page-tools")
        app.buttons["Reader"].tap()
        let reader = app.webViews["reader"]
        wait(reader)
        until("no article in the reader") { reader.staticTexts["Later on"].exists }
        check(!reader.staticTexts["Menu words"].exists, "the reader shows the menu")
        settle()
        shot("reader")
        app.buttons["Read Later"].tap()
        app.buttons["Done"].firstMatch.tap()
        settle(1)
        site.forget()
        app.buttons["tabs"].press(forDuration: 1)
        app.buttons["Reading List"].tap()
        let row = app.buttons["reading-item"].firstMatch
        wait(row)
        shot("reading-list")
        row.tap()
        until("the kept text didn’t open") { reader.staticTexts["Later on"].exists }
        check(site.asked.isEmpty, "the reading list needed the site: \(site.asked)")
    }

    /// The tab count and the save button change sides with back and reload.
    func testLeftHanded() async throws {
        try await begin(settings: "mobile: {unfolded_sideways: as_upright}")
        until("the page didn’t open", 40) { self.words["The Mill"].exists }
        let bar = app.otherElements["bar"], tabs = bar.buttons["tabs"], reload = bar.buttons["Reload"], save = bar.buttons["save-page"]
        wait(tabs)
        guard app.otherElements["bar"].frame.width > app.otherElements["bar"].frame.height else { throw XCTSkip("the controls are at the side") }
        check(tabs.frame.minX > reload.frame.minX, "the tab count isn’t at the right to begin with")
        openAllSettings()
        pageSwitch(app.switches["left-handed"].firstMatch)
        app.switches["left-handed"].firstMatch.switches.firstMatch.tap()
        shot("left-handed-setting")
        app.buttons["Done"].firstMatch.tap()
        until("the bar didn’t turn round") { tabs.exists && tabs.frame.maxX < reload.frame.minX && save.frame.maxX < reload.frame.minX }
        point(window.midX, 90).tap()
        settle(1)
        shot("left-handed")
        check(tabs.isHittable && reload.isHittable, "the bar isn’t there")
    }

    /// Two pages next to each other where the screen is wide, and a swipe turns them.
    func testReaderIsABook() async throws {
        try await begin(settings: "mobile: {unfolded_sideways: as_upright}")
        stand(wide: true)
        guard window.width > window.height, window.height > 500 else { throw XCTSkip("only a wide screen with room") }
        until("the page didn’t open", 40) { self.words["The Mill"].exists }
        tools()
        app.buttons["Reader"].tap()
        let reader = app.webViews["reader"], later = reader.staticTexts["Later on"]
        wait(later)
        settle(1)
        shot("reader-book")
        check(abs(reader.frame.midX - window.midX) < 2 && reader.frame.width > window.width * 0.9, "the book doesn’t fill the screen: \(reader.frame)")
        app.buttons["Text Style"].tap()
        for _ in 0..<14 { app.buttons["Bigger text"].tap() }
        shot("reader-book-style")
        point(window.width / 2, window.height - 30).tap()
        settle(1)
        let before = later.frame.minX
        drag(point(window.width * 0.8, window.height * 0.6), point(window.width * 0.2, window.height * 0.6), speed: 900, hold: 0)
        settle(1)
        shot("reader-book-turned")
        check(before - later.frame.minX > reader.frame.width / 2 - 3, "a swipe didn’t turn the page: \(before) → \(later.frame.minX)")
        app.buttons["Text Style"].tap()
        pageSwitch(app.switches["reader-book"].firstMatch)
        app.switches["reader-book"].firstMatch.switches.firstMatch.tap()
        settle(1)
        shot("reader-one-column")
    }

    /// An open iPhone Duo loads sites as a computer does, and one tab can go back to the phone's.
    func testDesktopWhenOpen() async throws {
        guard env["DEVICE"]?.hasPrefix("open") == true else { throw XCTSkip("only an open iPhone Duo") }
        try await begin("<p id=w></p><script>document.getElementById('w').textContent = navigator.userAgent.includes('iPhone') ? 'Phone version' : 'Computer version'</script>", settings: "mobile: {unfolded_sideways: as_upright}")
        until("not the computer’s version", 40) { self.words["Computer version"].exists }
        shot("open-desktop")
        tools()
        pageSwitch(app.switches["Desktop Site"])
        app.switches["Desktop Site"].switches.firstMatch.tap()
        app.buttons["Done"].firstMatch.tap()
        until("not the phone’s version", 20) { self.words["Phone version"].exists }
    }

    func testTextSizeDarkAndHistory() async throws {
        try await begin()
        until("the page didn’t open", 40) { self.words["The Mill"].exists }
        let before = words["The Mill"].frame.height
        shot("usual-size")
        tools()
        pageSwitch(app.buttons["Bigger text"])
        for _ in 0..<4 { app.buttons["Bigger text"].tap() }
        check(app.buttons["text-size"].label.contains("150"), app.buttons["text-size"].label)
        pageSwitch(app.switches["Dark Page"])
        app.switches["Dark Page"].switches.firstMatch.tap()
        app.buttons["Done"].firstMatch.tap()
        settle(1.5)
        check(words["The Mill"].frame.height > before * 1.2, "the text didn’t grow")
        shot("dark-big")
        app.buttons["tabs"].press(forDuration: 1)
        app.buttons["History"].tap()
        let row = app.buttons["visit"].firstMatch
        wait(row)
        shot("history")
        row.swipeLeft()
        app.buttons["Delete"].tap()
        until("the visit stayed") { !row.exists }
    }

    func testPictureMenuAndMessages() async throws {
        try await begin(open: ["/pic"])
        let picture = app.webViews.images["A teal box"]
        wait(picture, 40)
        settle(1)
        picture.press(forDuration: 1.2)
        // A press while the page still settles is taken for a scroll.
        if !app.buttons["Save to Photos"].waitForExistence(timeout: 5) { picture.press(forDuration: 1.5) }
        wait(app.buttons["Save to Photos"])
        shot("picture-menu")
        app.windows.firstMatch.at(0.5, 0.97).tap()
        settle(1)
        app.webViews.images["A linked box"].press(forDuration: 1.2)
        wait(app.buttons["Copy Picture"])
        check(app.buttons["Open in New Tab"].exists && app.buttons["Share Picture…"].exists, "the linked picture’s menu lacks something")
        shot("linked-picture-menu")
        app.windows.firstMatch.at(0.5, 0.97).tap()
        settle(1)
        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1'")).firstMatch.tap()
        wait(app.textFields["address"])
        app.textFields["address"].typeText(site.address + "/nag\n")
        wait(app.webViews.buttons["Nag me"])
        settle(1)
        app.webViews.buttons["Nag me"].tap()
        for _ in 0..<2 {
            wait(app.alerts.buttons["OK"])
            check(!app.alerts.buttons["Stop These Messages"].exists, "it offers to stop too early")
            app.alerts.buttons["OK"].tap()
            settle(1)
        }
        wait(app.alerts.buttons["Stop These Messages"])
        app.alerts.buttons["Stop These Messages"].tap()
        until("the messages went on") { self.words["All quiet"].exists && !self.app.alerts.buttons["Stop These Messages"].exists }
    }

    /// Tap a thing, hide it, and it stays away when the page loads again; then all of it comes back.
    func testHideSomething() async throws {
        try await begin(open: ["/promo"], more: ["/promo": phone + "<title>Shop</title><body style='margin:0;font:22px system-ui'><p style='padding:30px 20px'>What I came for</p><section class='promo' style='background:#fc6;padding:30px;height:160px'><button style='font:26px system-ui;padding:16px'>Buy now</button></section><p style='padding:20px'>The end</p>"])
        let ad = app.webViews.buttons["Buy now"]
        wait(ad, 40)
        settle(1)
        let place = ad.frame
        tools()
        app.buttons["Hide Something"].tap()
        wait(app.buttons["hide-done"])
        settle(0.6)
        taps(CGPoint(x: place.midX, y: place.midY), times: 1)
        wait(app.buttons["hide-this"])
        shot("hide-button")
        app.buttons["hide-bigger"].tap()
        settle(0.6)
        shot("hide-bigger")
        app.buttons["hide-this"].tap()
        until("it wasn’t hidden") { !ad.exists }
        check(words["What I came for"].exists && words["The end"].exists, "more than that is gone")
        shot("hidden-one")
        app.buttons["hide-undo"].tap()
        until("it didn’t come back") { ad.exists }
        settle(0.6)
        taps(CGPoint(x: place.midX, y: place.midY), times: 1)
        wait(app.buttons["hide-this"])
        app.buttons["hide-this"].tap()
        until("it wasn’t hidden again") { !ad.exists }
        app.buttons["hide-done"].tap()
        until("the pill stayed") { !self.app.buttons["hide-done"].exists }
        tools()
        pageSwitch(app.buttons["show-hidden"])
        shot("tools-hidden")
        app.buttons["show-hidden"].tap()
        app.buttons["Done"].firstMatch.tap()
        until("it didn’t come back from Page Tools") { ad.exists }
    }

    /// Pinch a page small and its tabs show as pictures: go to one, close one.
    func testTabGrid() async throws {
        try await begin(open: ["/", "/two"])
        until("the page didn’t open", 40) { self.app.webViews.firstMatch.exists }
        settle(3)
        let w = app.webViews.firstMatch.frame
        fingers([[(CGPoint(x: w.midX - 40, y: w.midY - 150), 0), (CGPoint(x: w.midX - 10, y: w.midY - 25), 0.6)], [(CGPoint(x: w.midX + 40, y: w.midY + 150), 0), (CGPoint(x: w.midX + 10, y: w.midY + 25), 0.6)]])
        wait(app.buttons["close-grid"])
        settle(1.5)
        shot("tab-grid")
        let cards = app.buttons.matching(identifier: "grid-tab")
        check(cards.count == 2, "\(cards.count) cards for 2 tabs")
        guard let other = cards.allElementsBoundByIndex.first(where: { !$0.isSelected }) else { return check(false, "no other tab") }
        other.tap()
        until("the grid stayed") { !self.app.buttons["close-grid"].exists }
        settle(1.5)
        app.buttons["tabs"].press(forDuration: 1)
        app.buttons["All Tabs as Pictures"].tap()
        wait(app.buttons["close-grid"])
        settle(1)
        shot("tab-grid-both")
        app.buttons.matching(identifier: "grid-close").firstMatch.tap()
        until("the tab didn’t close") { cards.count == 1 }
        app.buttons["close-grid"].tap()
        until("the grid stayed") { !self.app.buttons["close-grid"].exists }
    }

    /// With one page loaded at a time, what you typed is still in the first after you've been to another.
    func testFormStays() async throws {
        try await begin(settings: "mobile: { live_tabs: 1 }", open: ["/form", "/two"], more: ["/form": phone + "<title>Form</title><body style='font:24px system-ui;padding:40px 20px'><textarea aria-label=Story rows=4 style='font:24px system-ui;width:90%'></textarea><p>Write here</p>"])
        let box = app.webViews.textViews["Story"]
        wait(box, 40)
        settle(1)
        box.tap()
        box.typeText("Once upon")
        app.buttons["Done"].firstMatch.tap()
        settle(1)
        openTabs()
        // It hasn't loaded yet, so it has no title.
        row("127.0.0.1").tap()
        until("the other tab didn’t open") { self.words["The second page"].exists }
        settle(3)
        openTabs()
        row("Form").tap()
        wait(box)
        check((box.value as? String)?.contains("Once upon") == true, "what I typed is gone: \(box.value ?? "")")
    }

    func testForgetWebsite() async throws {
        try await begin()
        until("the page didn’t open", 40) { self.words["The Mill"].exists }
        tools()
        pageSwitch(app.buttons["Forget This Website…"])
        app.buttons["Forget This Website…"].tap()
        wait(app.alerts.buttons["Forget"])
        shot("forget")
        app.alerts.buttons["Forget"].tap()
        until("the page stayed open") { !self.words["The Mill"].exists }
        app.buttons["tabs"].press(forDuration: 1)
        app.buttons["History"].tap()
        until("the visit stayed") { !self.app.buttons["visit"].exists && self.app.navigationBars["History"].exists }
    }

    func testCopyAsMarkdown() async throws {
        try await begin()
        until("the page didn’t open", 40) { self.words["The Mill"].exists }
        tools()
        app.buttons["Copy as Markdown"].tap()
        wait(app.staticTexts["Copied as Markdown"])
        settle(3)
        tools()
        app.buttons["Mini Player"].tap()
        until("nothing about the missing video") { self.app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'No video to float'")).firstMatch.exists }
    }

    /// A finger in the middle of the page goes back and forward, but not on a carousel, nor up and down, nor a short way.
    func testSwipeAnywhere() async throws {
        let cards = (1...8).map { "<div style='flex:0 0 200px;height:140px;background:#9cf'>Card \($0)</div>" }.joined()
        try await begin(open: ["/"], more: ["/row": phone + "<title>Row</title><body style='margin:0;font:22px system-ui'><div id=row style='display:flex;gap:10px;overflow-x:auto;margin-top:80px'>\(cards)</div><p style='padding:150px 20px 900px'>Plain words</p>"])
        until("the page didn’t open", 40) { self.words["The Mill"].exists }
        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1'")).firstMatch.tap()
        go(site.address + "/row")
        until("the second page didn’t open") { self.words["Plain words"].exists }
        settle(1.5)
        let w = app.webViews.firstMatch.frame, plain = words["Plain words"].frame.midY, row = words["Card 1"].frame.midY
        func across(_ y: CGFloat, _ from: Double, _ to: Double) { stroke([CGPoint(x: w.minX + w.width * from, y: y), CGPoint(x: w.minX + w.width * to, y: y)], seconds: 0.5) }
        across(plain, 0.4, 0.5)
        settle()
        check(words["Plain words"].exists, "a short move went back")
        across(row, 0.3, 0.9)
        settle()
        check(words["Plain words"].exists, "a swipe on the carousel went back")
        across(plain, 0.3, 0.85)
        if !words["The Mill"].waitForExistence(timeout: 6) { return check(false, "it didn’t go back:\n" + logged("swipe")) }
        settle(1.5)
        across(w.midY, 0.8, 0.2)
        until("it didn’t go forward") { self.words["Plain words"].exists }
    }

    func testCookieBannerIsAnswered() async throws {
        let banner = "<div id='cookie-box' style='position:fixed;bottom:0;background:#eee;padding:20px'>We use cookies. <button onclick=\"this.parentNode.remove(); document.body.append('You said no')\">Reject all</button><button>Accept all</button></div>"
        try await begin(banner)
        until("the banner wasn’t answered", 40) { self.words["You said no"].exists }
        try await begin(banner, settings: "privacy: { cookie_banners: off }")
        until("the page didn’t open", 40) { self.words["The Mill"].exists }
        settle(3)
        check(app.webViews.buttons["Reject all"].exists, "the banner was answered although that’s off")
    }

    func testPrivateTabsLock() async throws {
        more["VALERIE_LOCK"] = "1"
        try await begin()
        until("the page didn’t open", 40) { self.words["The Mill"].exists }
        app.buttons["tabs"].press(forDuration: 1)
        app.buttons["New Private Tab"].tap()
        wait(app.textFields["address"])
        app.textFields["address"].typeText(site.address + "/two\n")
        until("the private page didn’t open") { self.words["The second page"].exists }
        XCUIDevice.shared.press(.home)
        settle(2)
        app.activate()
        // The stand-in for Face ID says yes at once, so the page comes back by itself.
        until("the private page didn’t come back") { self.words["The second page"].exists && !self.app.buttons["unlock-private"].exists }
        shot("private-back")
    }
}
