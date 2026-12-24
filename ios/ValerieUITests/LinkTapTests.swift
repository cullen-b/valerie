import Network
import XCTest

/// Two quick taps on a link or where there's nothing to press, or one tap with two fingers. The pages come from a small server in here, which can be slow on purpose
/// and knows when the app asked for what.
@MainActor final class LinkTapTests: Walk {
    private var site: Site!

    private func begin(_ body: String, phone: Bool = true, settings: String? = nil, slow: Double = 0, quick: Bool = false) async throws {
        site = try await Site(main: (phone ? "<meta name=viewport content='width=device-width'>" : "") + "<title>First</title><body style='font:24px system-ui;margin:0;padding:80px 24px\(quick ? ";touch-action:manipulation" : "")'>" + times + body, slow: slow)
        try launch("linktaps", synced: false, open: [site.address + "/"], settings: settings)
        wait(app.webViews.firstMatch, 40)
        wait(app.webViews.staticTexts["The first page"], 40)
        settle(1.5)
    }

    private var tabs: Int { Int(app.buttons["tabs"].firstMatch.label.split(separator: " ").first ?? "") ?? -1 }
    private var onFirst: Bool { app.webViews.staticTexts["The first page"].exists }
    private func middle(_ link: String) -> CGPoint {
        let f = app.webViews.links[link].firstMatch.frame
        check(app.windows.firstMatch.frame.insetBy(dx: 0, dy: 30).contains(CGPoint(x: f.midX, y: f.midY)), "the link \(link) is off the screen: \(f)")
        return CGPoint(x: f.midX, y: f.midY)
    }
    private let head = "<p>The first page</p>"
    /// The page tells the site when fingers come and go, so a late second tap shows as the test’s fault.
    private let times = "<script>for(const k of ['touchstart','touchend'])addEventListener(k,()=>navigator.sendBeacon('/'+k+'-'+Math.round(performance.now())),{passive:true})</script>"

    /// One more tab, and you're still on the page.
    private func expectBehind(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
        until("\(what): no tab opened", 8, file: file, line: line) { self.tabs == 2 }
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

    /// The link is in view on every screen, also a closed iPhone Duo's.
    private let near = "<p><a href='/two'>A link</a></p><div style='height:2500px'></div>"
    private let long = "<div style='height:500px'></div><p><a href='/two'>A link</a></p><div style='height:2500px'></div>"

    /// This page doesn't zoom on a double tap, so WebKit lets the first one go at once: mostly it has already opened the link.
    func testDoubleTapAfterTheLinkOpened() async throws {
        try await begin(head + near, quick: true)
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
        try await begin(head + near, slow: 2, quick: true)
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
        try await begin(head + near, settings: "mobile: {double_tap_link: new_tab}")
        twoTaps(middle("A link"))
        until("it didn’t switch", 15) { self.app.webViews.staticTexts["The second page"].exists && self.tabs == 2 }
    }

    private var barOpen: Bool { app.textFields["address"].exists }

    private func twoTaps(on e: XCUIElement) { twoTaps(CGPoint(x: e.frame.midX, y: e.frame.midY)) }

    /// The search field is there, with the keyboard up, and the page is as it was.
    private func expectBar(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
        until("\(what): the command bar didn’t open", 8, file: file, line: line) { self.barOpen && self.app.keyboards.count > 0 }
        check(app.textFields["address"].value(forKey: "hasKeyboardFocus") as? Bool == true, "\(what): the field isn’t focused", file: file, line: line)
        print("LINKTAP \(what): the command bar is open")
        // Just above its panel, which nearly fills a closed iPhone Duo.
        let panel = app.descendants(matching: .any)["command-bar"].firstMatch.frame
        print("LINKTAP \(what): the panel is at \(panel)")
        if panel.minY > 40 { point(panel.midX, panel.minY / 2).tap() } else { point(panel.maxX + 20, panel.midY).tap() }
        until("\(what): the command bar didn’t close", file: file, line: line) { !self.barOpen }
        settle(0.8)
        check(tabs == 1 && onFirst, "\(what): \(tabs) tabs", file: file, line: line)
    }

    func testTwoTapsOnNothingOpenTheCommandBar() async throws {
        try await begin(head + "<p>Just some words</p><img alt='A picture' width=200 height=80 src=\"data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg'><rect width='200' height='80' fill='teal'/></svg>\"><iframe src='/words' style='display:block;width:100%;height:120px;border:0'></iframe>")
        twoTaps(on: app.webViews.staticTexts["Just some words"])
        shot("pagetap-bar")
        expectBar("plain text")
        twoTaps(on: app.webViews.images["A picture"])
        expectBar("a picture")
        twoTaps(on: app.webViews.staticTexts["Words in a frame"])
        expectBar("text in a frame")
        let f = app.webViews.staticTexts["Words in a frame"].frame
        twoTaps(CGPoint(x: f.midX, y: f.maxY + 160))
        expectBar("blank space")
    }

    /// Everything here takes taps in its own way, so the command bar stays away.
    func testTwoTapsOnSomethingLeaveItAlone() async throws {
        let things = [("A button", "<button>A button</button>"), ("An anchor", "<a href='#down'>An anchor</a>"), ("A script", "<a href='javascript:void 0'>A script</a>"),
                      ("A label", "<label><input type=checkbox> A label</label>"), ("A role", "<span role=button>A role</span>"), ("A pointer", "<span style='cursor:pointer'>A pointer</span>"),
                      ("An attribute", "<span onclick='1'>An attribute</span>"), ("A keeper", "<span id=keeper>A keeper</span>"), ("A changer", "<span id=changer>A changer</span><span id=n></span>"),
                      ("A carousel", "<span style='display:block;touch-action:pan-y'>A carousel</span>"), ("An editor", "<span contenteditable>An editor</span>")]
        for part in [things.prefix(6), things.suffix(5)] {
            try await begin(head + part.map { "<p>\($0.1)</p>" }.joined() + """
                <script>const at = (id, kind, f) => document.getElementById(id)?.addEventListener(kind, f, {passive: false});
                at('keeper', 'touchend', e => e.preventDefault()); at('changer', 'click', () => n.textContent += '!');</script><p id=down>Down</p>
                """, quick: true)
            for (name, _) in part {
                twoTaps(on: app.webViews.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch)
                settle(1.2)
                print("LINKTAP \(name): bar \(barOpen), \(tabs) tabs")
                check(!barOpen && tabs == 1 && onFirst, "\(name): bar \(barOpen), \(tabs) tabs")
            }
            app.terminate()
        }
    }

    func testTwoTapsOnAVideoOrCanvas() async throws {
        try await begin(head + """
            <video controls playsinline style='display:block;width:300px;height:120px;background:#000'></video>
            <div style='position:relative'><canvas style='display:block;width:300px;height:100px;background:#ccc'></canvas><div style='position:absolute;inset:0'>Over a canvas</div></div>
            """)
        let words = app.webViews.staticTexts["Over a canvas"], f = words.frame
        twoTaps(on: words)
        expectNothing("over a canvas")
        check(!barOpen, "the command bar opened over a canvas")
        twoTaps(CGPoint(x: 100, y: f.minY - 60))
        expectNothing("a video")
        check(!barOpen, "the command bar opened over a video")
    }

    func testTwoTapsInAFieldSelectTheWord() async throws {
        try await begin(head + "<p><input value='fieldwords' style='font-size:24px;width:250px'></p>")
        let field = app.webViews.textFields.firstMatch
        field.tap()
        settle(1)
        twoTaps(CGPoint(x: field.frame.minX + 50, y: field.frame.midY))
        settle(1)
        check(!barOpen, "the command bar opened")
        app.typeText("x")
        print("LINKTAP the field says \(field.value as? String ?? "-")")
        check(field.value as? String == "x", "the word wasn’t selected: \(field.value ?? "-")")
    }

    func testPageTapSettings() async throws {
        for setting in ["zoom", "off"] {
            try await begin(head + "<p>Just some words</p><a href='/two'>A link</a>", settings: "mobile: {double_tap_page: \(setting)}")
            twoTaps(on: app.webViews.staticTexts["Just some words"])
            settle(1.5)
            check(!barOpen && tabs == 1 && onFirst, "\(setting): the command bar opened")
            app.terminate()
        }
    }

    func testTwoTapsOnTheStartPage() async throws {
        try launch("linktaps-start", synced: false, space: "Mobile")
        settle(2)
        let f = app.windows.firstMatch.frame
        twoTaps(CGPoint(x: f.midX, y: f.height * 0.16))
        until("the command bar didn’t open", 8) { self.barOpen }
    }

    /// A button gets as many presses out of two quick taps as it does without all this.
    func testAButtonGetsItsTaps() async throws {
        var pressed: [String] = []
        for settings in ["mobile: {double_tap_link: off, two_finger_tap_link: off, double_tap_page: off}", "mobile: {}"] {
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
        try await begin(head + near, settings: "mobile: {double_tap_link: off, two_finger_tap_link: off}")
        twoTaps(middle("A link"))
        until("the link didn’t open", 15) { self.app.webViews.staticTexts["The second page"].exists }
        check(tabs == 1, "\(tabs) tabs")
    }

    /// A page made for computers: here WebKit itself waits for a second tap, to zoom.
    func testAPageThatZooms() async throws {
        for setting in ["zoom", "command_bar"] {
        try await begin("<div style='width:940px;font-size:44px'><p>The first page</p><p><a href='/two'>A link</a></p><p style='width:420px'>Some words in a narrow column that a double tap makes bigger, as it always did.</p></div>", phone: false, settings: "mobile: {double_tap_page: \(setting)}")
        let was = app.webViews.links["A link"].firstMatch.frame.width
        twoTaps(middle("A link"))
        expectBehind("a page that zooms")
        check(abs(app.webViews.links["A link"].firstMatch.frame.width - was) < 1, "it zoomed as well")
        let words = app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Some words'")).firstMatch
        let before = words.frame
        twoTaps(CGPoint(x: before.midX, y: before.midY))
        settle(1.5)
        print("LINKTAP \(setting): \(before.width) to \(words.frame.width), bar \(barOpen)")
        check(barOpen == (setting == "command_bar"), "\(setting): bar \(barOpen)")
        check((words.frame.width > before.width * 1.2) == (setting == "zoom"), "\(setting): \(before.width) to \(words.frame.width)")
        app.terminate()
        }
    }

    func testALinkInAFrame() async throws {
        try await begin(head + "<iframe src='/frame' style='width:100%;height:200px;border:0'></iframe>")
        wait(app.webViews.links["A link"].firstMatch)
        twoTaps(middle("A link"))
        expectBehind("a frame")
        check(app.webViews.links["A link"].firstMatch.exists, "the frame went somewhere else")
    }

    /// From when the finger is played to when the page asks the site for something, with these taps and without them.
    func testOneTapIsAsFastAsBefore() async throws {
        var found: [String: [Double]] = [:]
        for round in 0..<2 {
            for (name, settings) in [("off", "mobile: {double_tap_link: off, two_finger_tap_link: off, double_tap_page: off}"), ("on", "mobile: {}")] {
                try await begin(head + "<p><a href='/two'>A link</a></p><p><button onclick=\"fetch('/pressed')\">A button</button></p>", settings: settings)
                for _ in 0..<(round == 0 ? 7 : 6) {
                    let button = app.webViews.buttons["A button"].frame
                    for (what, path, p) in [("button", "/pressed", CGPoint(x: button.midX, y: button.midY)), ("link", "/two", middle("A link"))] {
                        site.forget()
                        let from = Date()
                        taps(p, times: 1, every: 0.1)
                        until("the \(what) did nothing", 15) { self.site.asked.contains { $0.path == path } }
                        if let at = site.asked.first(where: { $0.path == path })?.at { found["\(what) \(name)", default: []].append(at.timeIntervalSince(from) * 1000) }
                        settle(0.5)
                    }
                    until("the link didn’t open", 15) { self.app.webViews.staticTexts["The second page"].exists }
                    app.buttons["Back"].firstMatch.tap()
                    wait(app.webViews.links["A link"].firstMatch)
                    settle(0.8)
                }
                app.terminate()
            }
        }
        for what in ["link", "button"] {
            func usual(_ name: String) -> Double { let v = (found["\(what) \(name)"] ?? [0]).sorted(); return v[v.count / 2] }
            print("LINKTAP time from tap to request, a \(what): without \(Int(usual("off"))) ms, with \(Int(usual("on"))) ms")
            check(usual("on") < usual("off") + 40, "one tap on a \(what) got slower: \(usual("off")) to \(usual("on")) ms")
        }
        print("LINKTAP all: \(found.mapValues { $0.map { Int($0) } })")
    }
}

/// A web site with a few pages, inside the test. It answers on its own thread, because the tests sleep on the main one.
nonisolated final class Site: @unchecked Sendable {
    struct Ask: CustomStringConvertible { var path: String; var at: Date; var description: String { path } }
    private let listener: NWListener, queue = DispatchQueue(label: "site"), lock = NSLock()
    private let pages: [String: String], slow: Double
    private var log: [Ask] = []
    var asked: [Ask] { lock.withLock { log } }
    func forget() { lock.withLock { log = [] } }
    var address: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)" }

    init(main: String, slow: Double = 0, more: [String: String] = [:]) async throws {
        let phone = "<meta name=viewport content='width=device-width'>"
        pages = ["/": main, "/frame": phone + "<body style='font:24px system-ui'><p><a href='/two'>A link</a></p>",
                 "/words": phone + "<body style='font:24px system-ui'><p>Words in a frame</p>", "/pressed": "ok",
                 "/two": phone + "<title>Second</title><body style='font:24px system-ui;padding:80px 24px'><p>The second page</p>",
                 "/route": phone + "<title>Second</title><p>The route’s own page</p>"].merging(more) { $1 }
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
            let body = Data(((path.hasSuffix(".txt") || path.hasPrefix("/repos/") ? "" : "<!doctype html><meta charset=utf-8>") + (page ?? "Nothing here")).utf8)
            let reply = Data("HTTP/1.1 \(page == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: text/html\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8) + body
            queue.asyncAfter(deadline: .now() + (path == "/two" ? slow : 0)) { c.send(content: reply, completion: .contentProcessed { _ in c.cancel() }) }
        }
    }
}
