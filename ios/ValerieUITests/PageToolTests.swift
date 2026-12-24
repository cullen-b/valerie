import XCTest

/// Page Tools, the reader, the reading list, history, private tabs and what happens when a page misbehaves.
@MainActor final class PageToolTests: Walk {
    private var site: Site!
    private let phone = "<meta name=viewport content='width=device-width'>"
    private var words: XCUIElementQuery { app.webViews.staticTexts }

    private func begin(_ extra: String = "", settings: String? = nil, open: [String]? = nil) async throws {
        let long = String(repeating: "The river ran past the mill and on to the sea, as it had for years. ", count: 8)
        let icon = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAMgAAAB4CAIAAAA48Cq8AAAA6klEQVR42u3SQQkAAAwDsUqv9Hkoewai4LikhX8SYCyMhbHAWBgLY4GxMBbGAmNhLIwFxsJYGAuMhbEwFhgLY2EsMBbGwlhgLIyFscBYGAtjgbEwFsYCY2EsjAXGwlgYC4yFsTAWGAtjYSwwFsbCWGAsjIWxwFgYC2OBsTAWxgJjYSyMBcbCWBgLjIWxMBYYC2NhLDAWxsJYYCyMhbHAWBgLY4GxMBbGAmNhLIwFxsJYGAtjqYCxMBbGAmNhLIwFxsJYGAuMhbEwFhgLY2EsMBbGwlhgLIyFscBYGAtjgbEwFsYCY2EsjAWLAyffxXTp5nHzAAAAAElFTkSuQmCC"
        let article = phone + "<title>The Mill</title><body style='font:20px system-ui;background:#fff'><nav>Menu words</nav><article><h1>The Mill</h1><p>\(long)</p><h2>Later on</h2><p>\(long)</p></article>\(extra)"
        site = try await Site(main: article, more: ["/pic": phone + "<title>Pic</title><body><img alt='A teal box' style='display:block;width:300px;height:200px' src=\"\(icon)\"><p>Below the picture</p><a href='/two'><img alt='A linked box' style='display:block;width:300px;height:200px' src=\"\(icon)\"></a>",
                                                   "/nag": phone + "<title>Nag</title><body><button style='font-size:30px' onclick=\"for (let i = 1; i < 9; i++) alert('Message ' + i); document.body.append(Object.assign(document.createElement('p'), { textContent: 'All quiet' }))\">Nag me</button>"])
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
import XCTest

/// Page Tools, the reader, the reading list, history, private tabs and what happens when a page misbehaves.
@MainActor final class PageToolTests: Walk {
    private var site: Site!
    private let phone = "<meta name=viewport content='width=device-width'>"
    private var words: XCUIElementQuery { app.webViews.staticTexts }

    private func begin(_ extra: String = "", settings: String? = nil, open: [String]? = nil) async throws {
        let long = String(repeating: "The river ran past the mill and on to the sea, as it had for years. ", count: 8)
        let icon = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAMgAAAB4CAIAAAA48Cq8AAAA6klEQVR42u3SQQkAAAwDsUqv9Hkoewai4LikhX8SYCyMhbHAWBgLY4GxMBbGAmNhLIwFxsJYGAuMhbEwFhgLY2EsMBbGwlhgLIyFscBYGAtjgbEwFsYCY2EsjAXGwlgYC4yFsTAWGAtjYSwwFsbCWGAsjIWxwFgYC2OBsTAWxgJjYSyMBcbCWBgLjIWxMBYYC2NhLDAWxsJYYCyMhbHAWBgLY4GxMBbGAmNhLIwFxsJYGAtjqYCxMBbGAmNhLIwFxsJYGAuMhbEwFhgLY2EsMBbGwlhgLIyFscBYGAtjgbEwFsYCY2EsjAWLAyffxXTp5nHzAAAAAElFTkSuQmCC"
        let article = phone + "<title>The Mill</title><body style='font:20px system-ui;background:#fff'><nav>Menu words</nav><article><h1>The Mill</h1><p>\(long)</p><h2>Later on</h2><p>\(long)</p></article>\(extra)"
        site = try await Site(main: article, more: ["/pic": phone + "<title>Pic</title><body><img alt='A teal box' style='display:block;width:300px;height:200px' src=\"\(icon)\"><p>Below the picture</p><a href='/two'><img alt='A linked box' style='display:block;width:300px;height:200px' src=\"\(icon)\"></a>",
                                                   "/nag": phone + "<title>Nag</title><body><button style='font-size:30px' onclick=\"for (let i = 1; i < 9; i++) alert('Message ' + i); document.body.append(Object.assign(document.createElement('p'), { textContent: 'All quiet' }))\">Nag me</button>"])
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

    func testCookieBannerIsAnswered() async throws {
        let banner = "<div id='cookie-box' style='position:fixed;bottom:0;background:#eee;padding:20px'>We use cookies. <button onclick=\"this.parentNode.remove(); document.body.append('You said no')\">Reject all</button><button>Accept all</button></div>"
        try await begin(banner)
        until("the banner wasn’t answered", 40) { self.words["You said no"].exists }
        try await begin(banner, settings: "privacy: { cookie_banners: off }")
        until("the page didn’t open", 40) { self.words["The Mill"].exists }
        settle(3)
        check(app.webViews.buttons["Reject all"].exists, "the banner was answered although that’s off")
    }

    func testBlockedPageSaysSo() async throws {
        try await begin(open: ["https://awin1.com/"])
        wait(app.staticTexts["awin1.com is blocked"], 60)
        check(app.buttons["Open Anyway"].exists, "no way past it")
        shot("blocked")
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
