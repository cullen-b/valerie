import XCTest

/// The room of the floating bar is taken from a page once: either the page ends above the bar and `env(safe-area-inset-bottom)` is 0,
/// or it runs on under the bar and that says how much is covered.
final class BarRoomTests: Walk {
    /// The bar stands at the bottom everywhere, also on an open iPhone Duo held sideways.
    private let settings = "spaces: [{name: Personal}]\nmobile: {unfolded_sideways: as_upright}"
    private var wrong: [String] = []

    /// Says what the page measures, on a button at the top of what the page thinks is its screen.
    private func page(_ name: String, cover: Bool, css: String, body: String) -> String {
        """
        <!doctype html><meta charset=utf-8><meta name=viewport content='width=device-width, initial-scale=1\(cover ? ", viewport-fit=cover" : "")'><title>\(name)</title>
        <style>*{box-sizing:border-box}body{margin:0;font:17px system-ui;background:#dfe7f2}i{position:fixed;top:0;width:1px;visibility:hidden}
        #m{position:fixed;top:0;left:0;width:100%;height:24px;border:0;font:11px ui-monospace;background:#fd6;z-index:2}
        textarea,button:not(#m){height:44px;font:17px system-ui;border:0;border-radius:0}textarea{background:#383;color:#fff}button:not(#m){background:#c33;color:#fff;width:90px}\(css)</style>
        <button id=m></button><i id=d style='height:100dvh'></i><i id=s style='height:100svh'></i><i id=v style='height:100vh'></i><i id=e style='height:env(safe-area-inset-bottom)'></i>
        \(body)<script>setInterval(()=>{let t='\(name) '+Math.round(innerHeight);for(const k of 'dsve')t+=' '+Math.round(document.getElementById(k).getBoundingClientRect().height);if(m.textContent!=t)m.textContent=t},100)</script>
        """
    }
    private var chat: String {
        page("Chat", cover: true, css: "body{height:100vh;height:100dvh;display:flex;flex-direction:column;overflow:hidden}main{flex:1;min-height:0;overflow:auto;padding:30px 16px}.dock{display:flex;padding-bottom:env(safe-area-inset-bottom);background:#203050}textarea{flex:1}",
             body: "<main>" + String(repeating: "<p>Words to read.</p>", count: 40) + "</main><div class=dock><textarea aria-label=Reply></textarea><button>Send</button></div>")
    }
    private func long(_ name: String, cover: Bool) -> String {
        page(name, cover: cover, css: "body{padding:30px 16px 52px}.fixed{position:fixed;left:0;right:0;bottom:0;display:flex}textarea{flex:1}",
             body: String(repeating: "<p>Words to read.</p>", count: 200) + "<p>The last line</p><div class=fixed><textarea aria-label=Reply></textarea><button>Send</button></div>")
    }

    /// Dark rows from side to side on a white page, with nothing fixed to the bottom.
    private func rows(cover: Bool) -> String {
        page("Rows", cover: cover, css: "body{background:#fff}p{margin:0;height:60px;background:#246;color:#fff}", body: String(repeating: "<p>Words to read.</p>", count: 60) + "<p>The last line</p>")
    }

    private var window: CGRect { app.windows.firstMatch.frame }
    private func meter(_ name: String) -> XCUIElement { app.webViews.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name + " ")).firstMatch }

    /// Notes what's wrong and goes on, so that one run says it for every state.
    private func need(_ ok: Bool, _ what: String) { if !ok { wrong.append(what); print("BARROOM wrong: \(what)") } }

    /// Where the controls start. It stays the same while the bar is away.
    private var low: CGFloat = 0
    private func measure(_ name: String, _ when: String) {
        let m = meter(name)
        settle()
        let n = m.label.split(separator: " ").dropFirst().compactMap { Double($0) }
        guard n.count == 5 else { return need(false, "\(name), \(when): no numbers in \(m.label)") }
        let top = m.frame.minY, end = top + n[0], env = n[4], covered = window.maxY - low
        print("BARROOM \(this) \(name) | \(when) | window \(Int(window.width))x\(Int(window.height)) covered \(Int(covered)) top \(Int(top)) | inner \(Int(n[0])) dvh \(Int(n[1])) svh \(Int(n[2])) vh \(Int(n[3])) env \(Int(env))")
        let short = abs(end - low) < 14 && env == 0, tall = abs(end - window.maxY) < 2 && abs(env - covered) < 14
        need(short || tall, "\(name), \(when): the page ends at \(end) of \(window.maxY), the bar starts at \(low), and env says \(env)")
        // 100vh is the large viewport, as in Safari: it may reach under the bar, where the page scrolls.
        need(abs(n[1] - n[0]) < 1.5 && abs(n[2] - n[0]) < 1.5 && n[3] > n[0] - 1.5, "\(name), \(when): dvh, svh and vh are \(n[1...3]), but the page is \(n[0]) high")
        guard name != "Rows" else { return }
        let reply = app.webViews.textViews["Reply"].firstMatch.frame
        need(reply.maxY <= low + 1 && reply.maxY > low - 24, "\(name), \(when): the field ends at \(reply.maxY), the bar starts at \(low)")
    }
    private var this: String { env["DEVICE"] ?? UIDevice.current.name }

    private func typing(_ name: String, _ when: String, meanwhile: () -> Void = {}) {
        let reply = app.webViews.textViews["Reply"].firstMatch, keys = app.keyboards.firstMatch
        // A busy simulator can miss a tap that comes right after the page has moved.
        for _ in 0..<2 where !keys.exists {
            reply.middle.tap()
            _ = keys.waitForExistence(timeout: 8)
        }
        settle(1.5)
        let done = app.buttons["Done"].firstMatch, tools = app.toolbars.firstMatch, came = Date()
        var r = CGRect.zero, edge: CGFloat = 0
        // A busy simulator shows the keyboard a while before the page has moved out of its way.
        repeat {
            r = reply.frame
            edge = [keys, done, tools].filter(\.exists).map(\.frame).filter { $0.height > 10 && $0.minY > 60 }.map(\.minY).min() ?? window.maxY
        } while (r.maxY > edge + 1 || r.minY <= 0) && Date().timeIntervalSince(came) < 6
        let late = Date().timeIntervalSince(came)
        shot("\(name)-typing-\(when)")
        print("BARROOM \(this) \(name) | typing \(when) | after \(String(format: "%.1f", late)) s field \(r) keyboard \(keys.exists ? keys.frame : .zero) done \(done.exists ? done.frame : .zero) toolbar \(tools.exists ? tools.frame : .zero) | \(meter(name).label)")
        need(keys.exists && keys.frame.height > 100, "\(name), \(when): no keyboard")
        need(r.maxY <= edge + 1 && r.minY > 0, "\(name), typing \(when): the field ends at \(r.maxY), the keyboard and its toolbar start at \(edge)")
        meanwhile()
        // An iPad has no Done, and its own key for this would keep the keyboard small in every later test. So Send has to be in reach there.
        if done.exists { done.middle.tap() } else {
            let send = app.webViews.buttons["Send"].firstMatch
            // After a turn the page is back at its top, with the field behind the keyboard, as in Safari. The next letter brings it out.
            if keys.exists, send.frame.maxY > keys.frame.minY {
                app.typeText("a")
                until("typing didn’t bring the field out", 15) { send.frame.maxY <= keys.frame.minY + 1 }
            }
            send.middle.tap()
        }
        until("the keyboard stayed", 20) { !keys.exists }
    }

    private func begin(_ name: String, _ html: String) throws {
        // The tab list has no titles for such pages, only their addresses.
        let pages = [(name, html), ("Other", "<meta name=viewport content='width=device-width'><p>Another page</p>")]
        try launch("barroom", synced: false, open: pages.map { "data:text/html;page=\($0)," + $1.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! }, settings: settings)
        wait(meter(name), 40)
        settle(1.5)
        low = bar.frame.minY
    }

    private func walk(_ name: String, _ html: String) throws {
        try begin(name, html)
        shot("\(name)-fresh")
        measure(name, "fresh")
        for round in ["once", "twice"] {
            typing(name, round)
            measure(name, "keyboard closed \(round)")
        }
        shot("\(name)-closed")
        bar.buttons["Reload"].tap()
        settle(1.5)
        measure(name, "reloaded")
        for other in ["Other", name] {
            openTabs()
            row("page=" + other).middle.tap()
            settle(1.5)
        }
        measure(name, "another tab and back")
        if name != "Chat" {
            let w = window
            // Not as far as the end, where the bar always comes back.
            app.webViews.firstMatch.swipeUp(velocity: .slow)
            settle(1.5)
            need(!bar.isHittable || bar.frame.minY > low + 20, "\(name): the bar didn’t go away")
            shot("\(name)-bar-away")
            measure(name, "the bar away")
            app.webViews.firstMatch.swipeDown(velocity: .slow)
            settle(1.5)
            need(abs(bar.frame.minY - low) < 2, "\(name): the bar didn’t come back")
            measure(name, "the bar back")
            for _ in 0..<16 { drag(point(w.midX, w.height * 0.7), point(w.midX, w.height * 0.15), speed: 3000) }
            settle(2)
            shot("\(name)-end")
            let last = app.webViews.staticTexts["The last line"].firstMatch.frame, field = app.webViews.textViews["Reply"].firstMatch.frame
            need(last.maxY <= field.minY + 1 && last.minY > 0, "\(name): the last line ends at \(last.maxY), the field starts at \(field.minY)")
            measure(name, "at the end")
        }
        XCTAssertEqual(wrong, [])
    }

    func testChat() throws { try walk("Chat", chat) }
    func testCover() throws { try walk("Cover", long("Cover", cover: true)) }
    func testPlain() throws { try walk("Plain", long("Plain", cover: false)) }

    /// What scrolls runs on under the bar to the edge of the screen, and at the end the last line is above the bar.
    private func edge(cover: Bool) throws {
        try begin("Rows", rows(cover: cover))
        let kind = cover ? "cover" : "plain", w = window, web = app.webViews.firstMatch.frame
        need(abs(web.maxY - w.maxY) < 1, "\(kind): the page’s view ends at \(web.maxY) of \(w.maxY)")
        measure("Rows", "\(kind), at the top")
        shot("Rows-\(kind)-top")
        need(dark(under: "Rows-\(kind)-top") != false, "\(kind): nothing under the bar at the top of the page")
        drag(point(w.midX * 0.8, w.height * 0.6), point(w.midX * 0.8, w.height * 0.3), speed: 600)
        drag(point(w.midX * 0.8, w.height * 0.4), point(w.midX * 0.8, w.height * 0.6), speed: 300)
        settle()
        shot("Rows-\(kind)-middle")
        need(bar.frame.minY < low + 1, "\(kind): the bar isn’t there")
        need(dark(under: "Rows-\(kind)-middle") != false, "\(kind): nothing under the bar halfway")
        for _ in 0..<9 { drag(point(w.midX * 0.8, w.height * 0.7), point(w.midX * 0.8, w.height * 0.15), speed: 3000) }
        settle(2)
        shot("Rows-\(kind)-end")
        let last = app.webViews.staticTexts["The last line"].firstMatch.frame
        print("BARROOM \(this) Rows | \(kind), at the end | last line \(last) bar \(bar.frame)")
        need(last.maxY <= low + 1 && last.maxY > low - 80, "\(kind): the last line ends at \(last.maxY), the bar starts at \(low)")
        XCTAssertEqual(wrong, [])
    }
    func testUnderTheBarCover() throws { try edge(cover: true) }
    func testUnderTheBarPlain() throws { try edge(cover: false) }

    /// The page is there between the bar and the edge of the screen. Nil where pictures taken in here are black (a closed iPhone Duo).
    private func dark(under name: String) -> Bool? {
        let shots = XCUIScreen.screens.map { $0.screenshot().image }, image = shots.max { $0.size.width * $0.size.height < $1.size.width * $1.size.height }!
        func color(_ y: CGFloat) -> [UInt8] {
            var c = [UInt8](repeating: 0, count: 4)
            let g = CGContext(data: &c, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            UIGraphicsPushContext(g)
            // The picture may lie on its side; drawing it turns it.
            g.translateBy(x: 0, y: 1)
            g.scaleBy(x: 1, y: -1)
            image.draw(at: CGPoint(x: -image.size.width * 0.4, y: -image.size.height * y))
            UIGraphicsPopContext()
            return c
        }
        let page = color(0.4), under = color((window.maxY - 4) / window.height)
        print("BARROOM \(this) \(name) | color of the page \(page), under the bar \(under)")
        return page.prefix(3).allSatisfy { $0 < 8 } ? nil : under[0] < 120
    }

    /// Beside another page, where there's room for two.
    func testSplit() throws {
        guard this.hasPrefix("open") || UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("no room for two pages") }
        try begin("Chat", chat)
        openTabs()
        let page = app.webViews.firstMatch.frame, divider = app.descendants(matching: .any)["divider"].firstMatch
        // Above the tab list. The first drag on a busy simulator lifts the tab late.
        carry(row("page=Other"), to: point(page.maxX - page.width * 0.2, page.minY + page.height * 0.22), hold: 1.5)
        until("no second page") { divider.exists && !self.sheetOpen }
        settle(1.5)
        low = bar.frame.minY
        shot("Split")
        measure("Chat", "in a split")
        typing("Chat", "split")
        measure("Chat", "in a split, keyboard closed")
        // As narrow as it goes: the page must live through a half with little room, also with the keyboard up.
        func divide(_ x: CGFloat) { drag(divider.middle, point(x, divider.frame.midY), speed: 300, hold: 0.2); settle() }
        divide(divider.frame.midX - page.width * 0.2)
        shot("Split-narrow")
        measure("Chat", "in a narrow half")
        typing("Chat", "narrow") { divide(divider.frame.midX + 60) }
        measure("Chat", "in a half that moved while typing")
        XCTAssertEqual(wrong, [])
    }

    /// Turned both ways, and an open iPhone Duo closed and opened again: with the keyboard away, and with it up.
    func testTurns() throws {
        try begin("Chat", chat)
        func pose(_ p: String) {
            if this.hasPrefix("open") || this.hasPrefix("duo") { turn(p) } else { XCUIDevice.shared.orientation = p == "portrait" ? .portrait : .landscapeLeft }
            settle(1.5)
        }
        func look(_ when: String) {
            low = bar.frame.minY
            shot("Turns-\(when)")
            measure("Chat", when)
        }
        for p in ["landscape-left", "portrait", "landscape-left"] {
            pose(p)
            look(p)
            typing("Chat", p)
            measure("Chat", "\(p), keyboard closed")
        }
        typing("Chat", "turning") { pose("portrait") }
        look("turned while typing")
        if this.hasPrefix("open") {
            for p in ["fold-0", "fold-180"] { pose(p); settle(5); look(p) }
            typing("Chat", "folding") { pose("fold-0"); settle(5); pose("fold-180"); settle(5) }
            look("folded while typing")
        }
        XCTAssertEqual(wrong, [])
    }
}
