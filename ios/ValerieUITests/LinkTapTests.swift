import Network
import XCTest

/// Two quick taps on a link, or one with two fingers. The pages come from a small server in here, which can be slow on purpose
/// and knows when the app asked for what.
@MainActor final class LinkTapTests: Walk {
    private var site: Site!

    private func begin(_ body: String, phone: Bool = true, settings: String? = nil, slow: Double = 0, quick: Bool = false) async throws {
        site = try await Site(main: (phone ? "<meta name=viewport content='width=device-width'>" : "") + "<title>First</title><body style='font:24px system-ui;margin:0;padding:80px 24px\(quick ? ";touch-action:manipulation" : "")'>" + body, slow: slow)
        try launch("linktaps", synced: false, open: [site.address + "/"], settings: settings)
        wait(app.webViews.firstMatch, 40)
        wait(app.webViews.staticTexts["The first page"], 40)
        settle(1.5)
    }

    private var tabs: Int { Int(app.buttons["tabs"].firstMatch.label.split(separator: " ").first ?? "") ?? -1 }
    private var onFirst: Bool { app.webViews.staticTexts["The first page"].exists }
    private func middle(_ link: String) -> CGPoint {
        let f = app.webViews.links[link].firstMatch.frame
        return CGPoint(x: f.midX, y: f.midY)
    }
    private let head = "<p>The first page</p>"

    /// One more tab, and you're still on the page.
    private func expectBehind(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
        until("\(what): no tab opened, \(tabs)", 8, file: file, line: line) { self.tabs == 2 }
        settle(2.5)
        print("LINKTAP \(what): \(tabs) tabs, on the first page \(onFirst), asked for \(site.asked)")
        check(tabs == 2, "\(what): \(tabs) tabs", file: file, line: line)
        check(onFirst, "\(what): the page you were on is gone", file: file, line: line)
    }

    private func expectNothing(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
        settle(1.5)
        print("LINKTAP \(what): \(tabs) tabs, on the first page \(onFirst)")
        check(tabs == 1 && onFirst, "\(what): \(tabs) tabs", file: file, line: line)
    }

    private let long = "<div style='height:500px'></div><p><a href='/two'>A link</a></p><div style='height:2500px'></div>"

    /// This page doesn't zoom on a double tap, so WebKit lets the first one go at once: mostly it has already opened the link.
    func testDoubleTapAfterTheLinkOpened() async throws {
        try await begin(head + long, quick: true)
        let y = middle("A link")
        twoTaps(y)
        expectBehind("already open")
        check(abs(middle("A link").y - y.y) < 3, "the page scrolled")
    }

    func testDoubleTap() async throws {
        try await begin(head + long)
        app.webViews.firstMatch.swipeUp(velocity: .slow)
        settle(1.5)
        let y = middle("A link")
        twoTaps(y)
        expectBehind("a fast page")
        check(abs(middle("A link").y - y.y) < 3, "the page scrolled from \(y) to \(middle("A link"))")
        shot("linktap-after")
        // The new tab is right after this one, and it's the link's.
        openTabs()
        let rows = app.collectionViews.buttons.allElementsBoundByIndex.filter { $0.label.contains("First") || $0.label.contains("127.0.0.1") || $0.label.contains("Second") }.map { ($0.label, $0.frame.minY) }
        print("LINKTAP rows: \(rows)")
        check(rows.count >= 2 && rows[0].0.contains("First") && rows[1].1 > rows[0].1, "the new tab isn’t below its page: \(rows)")
    }

    /// The second page takes two seconds, so the first tap is still on its way.
    func testDoubleTapOnASlowSite() async throws {
        try await begin(head + long, slow: 2, quick: true)
        let y = middle("A link")
        twoTaps(y)
        expectBehind("a slow page")
        check(abs(middle("A link").y - y.y) < 3, "the page scrolled")
        // One tap still opens it.
        point(middle("A link").x, middle("A link").y).tap()
        until("one tap doesn’t open it any more", 15) { self.app.webViews.staticTexts["The second page"].exists }
        check(tabs == 2, "one tap opened a tab")
    }

    func testNewTabSetting() async throws {
        try await begin(head + long, settings: "mobile: {double_tap_link: new_tab}")
        twoTaps(middle("A link"))
        until("it didn’t switch", 15) { self.app.webViews.staticTexts["The second page"].exists && self.tabs == 2 }
    }

    func testPlainTextButtonsAndAnchors() async throws {
        try await begin(head + """
            <p>Just some words</p><p><button onclick="this.textContent='Pressed ' + (window.n = (window.n||0) + 1)">A button</button></p>
            <p><a href='#down'>An anchor</a></p><p><a href="javascript:void 0">A script</a></p><input value='fieldwords'><p id=down>Down</p>
            """)
        let words = app.webViews.staticTexts["Just some words"].frame
        twoTaps(CGPoint(x: words.midX, y: words.midY))
        expectNothing("plain text")
        let button = app.webViews.buttons["A button"].frame
        twoTaps(CGPoint(x: button.midX, y: button.midY))
        expectNothing("a button")
        twoTaps(middle("An anchor"))
        expectNothing("an anchor")
        twoTaps(middle("A script"))
        expectNothing("javascript:")
    }

    /// A button gets as many presses out of two quick taps as it does without all this.
    func testAButtonGetsItsTaps() async throws {
        var pressed: [String] = []
        for settings in ["mobile: {double_tap_link: off, two_finger_tap_link: off}", "mobile: {}"] {
            try await begin(head + "<p><button onclick=\"this.textContent='Pressed ' + (window.n = (window.n||0) + 1)\">A button</button></p>", settings: settings, quick: true)
            let f = app.webViews.buttons["A button"].frame
            twoTaps(CGPoint(x: f.midX, y: f.midY))
            settle(1.5)
            pressed.append(app.webViews.buttons.firstMatch.label)
            app.terminate()
        }
        print("LINKTAP a button: \(pressed)")
        check(pressed[0] == pressed[1], "\(pressed)")
    }

    private func routed(_ later: Int) -> String {
        head + """
        <p><a href='/route' id=go>A route</a></p><p id=view>Home view</p><script>
        const show = () => view.textContent = location.pathname === '/route' ? 'Route view' : 'Home view';
        go.onclick = e => { e.preventDefault(); setTimeout(() => { history.pushState({}, '', '/route'); show(); }, \(later)); };
        onpopstate = show;</script>
        """
    }

    func testAScriptsOwnLink() async throws {
        for later in [0, 600] {
            try await begin(routed(later), quick: true)
            twoTaps(middle("A route"))
            expectBehind("a script's link after \(later) ms")
            check(app.webViews.staticTexts["Home view"].exists, "the page stayed on its route")
            app.terminate()
        }
    }

    func testALinkThatOpensATab() async throws {
        for (name, link) in [("target=_blank", "<a href='/two' target=_blank>A link</a>"), ("window.open", "<a href='/two' onclick=\"window.open('/two');return false\">A link</a>")] {
            try await begin(head + "<p>\(link)</p>", quick: true)
            twoTaps(middle("A link"))
            expectBehind(name)
            app.terminate()
        }
    }

    func testTwoFingers() async throws {
        try await begin(head + "<p><a href='/two' style='display:block;padding:60px 0'>A link</a></p>")
        twoFingerTap(middle("A link"))
        expectBehind("two fingers")
        let words = app.webViews.staticTexts["The first page"].frame
        twoFingerTap(CGPoint(x: words.midX, y: words.midY))
        settle()
        check(tabs == 2, "two fingers on plain text opened a tab")
    }

    func testBothOff() async throws {
        try await begin(head + long, settings: "mobile: {double_tap_link: off, two_finger_tap_link: off}")
        twoTaps(middle("A link"))
        until("the link didn’t open", 15) { self.app.webViews.staticTexts["The second page"].exists }
        check(tabs == 1, "\(tabs) tabs")
    }

    /// A page made for computers: here WebKit itself waits for a second tap, to zoom.
    func testAPageThatZooms() async throws {
        try await begin("<div style='width:940px;font-size:44px'><p>The first page</p><p><a href='/two'>A link</a></p><p style='width:420px'>Some words in a narrow column that a double tap makes bigger, as it always did.</p></div>", phone: false)
        let was = app.webViews.links["A link"].firstMatch.frame.width
        twoTaps(middle("A link"))
        expectBehind("a page that zooms")
        check(abs(app.webViews.links["A link"].firstMatch.frame.width - was) < 1, "it zoomed as well")
        let words = app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Some words'")).firstMatch
        let before = words.frame
        twoTaps(CGPoint(x: before.midX, y: before.midY))
        settle(1.5)
        print("LINKTAP zoom: \(before.width) to \(words.frame.width)")
        check(words.frame.width > before.width * 1.2, "a double tap on words doesn’t zoom any more")
    }

    func testALinkInAFrame() async throws {
        try await begin(head + "<iframe src='/frame' style='width:100%;height:200px;border:0'></iframe>")
        wait(app.webViews.links["A link"].firstMatch)
        twoTaps(middle("A link"))
        expectBehind("a frame")
        check(app.webViews.links["A link"].firstMatch.exists, "the frame went somewhere else")
    }

    /// From when the finger is played to when the app asks for the page, with these taps and without them.
    func testOneTapIsAsFastAsBefore() async throws {
        var found: [String: [Double]] = [:]
        for round in 0..<2 {
            for (name, settings) in [("off", "mobile: {double_tap_link: off, two_finger_tap_link: off}"), ("on", "mobile: {}")] {
                try await begin(head + "<p><a href='/two'>A link</a></p>", settings: settings)
                for _ in 0..<(round == 0 ? 7 : 6) {
                    let p = middle("A link"), from = Date()
                    site.forget()
                    taps(p, times: 1, every: 0.1)
                    until("the link didn’t open", 15) { self.app.webViews.staticTexts["The second page"].exists }
                    if let at = site.asked.first(where: { $0.path == "/two" })?.at { found[name, default: []].append(at.timeIntervalSince(from) * 1000) }
                    app.buttons["Back"].firstMatch.tap()
                    wait(app.webViews.links["A link"].firstMatch)
                    settle(0.8)
                }
                app.terminate()
            }
        }
        func usual(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
        let off = usual(found["off"] ?? [0]), on = usual(found["on"] ?? [0])
        print("LINKTAP time from tap to request: without \(Int(off)) ms, with \(Int(on)) ms; all \(found.mapValues { $0.map { Int($0) } })")
        check(on < off + 40, "one tap got slower: \(off) to \(on) ms")
    }
}

/// A web site with a few pages, inside the test. It answers on its own thread, because the tests sleep on the main one.
private nonisolated final class Site: @unchecked Sendable {
    struct Ask: CustomStringConvertible { var path: String; var at: Date; var description: String { path } }
    private let listener: NWListener, queue = DispatchQueue(label: "site"), lock = NSLock()
    private let pages: [String: String], slow: Double
    private var log: [Ask] = []
    var asked: [Ask] { lock.withLock { log } }
    func forget() { lock.withLock { log = [] } }
    var address: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)" }

    init(main: String, slow: Double) async throws {
        let phone = "<meta name=viewport content='width=device-width'>"
        pages = ["/": main, "/frame": phone + "<body style='font:24px system-ui'><p><a href='/two'>A link</a></p>",
                 "/two": phone + "<title>Second</title><body style='font:24px system-ui;padding:80px 24px'><p>The second page</p>",
                 "/route": phone + "<title>Second</title><p>The route’s own page</p>"]
        self.slow = slow
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            c.start(queue: queue)
            answer(c)
        }
        listener.start(queue: queue)
        for _ in 0..<100 where (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
    }

    private func answer(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, _, _ in
            let words = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ")
            guard words.count > 1 else { return c.cancel() }
            let path = String(words[1]), page = pages[path]
            lock.withLock { log.append(Ask(path: path, at: Date())) }
            let body = Data(("<!doctype html><meta charset=utf-8>" + (page ?? "Nothing here")).utf8)
            let reply = Data("HTTP/1.1 \(page == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: text/html\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
            queue.asyncAfter(deadline: .now() + (path == "/two" ? slow : 0)) { c.send(content: reply, completion: .contentProcessed { _ in c.cancel() }) }
        }
    }
}
