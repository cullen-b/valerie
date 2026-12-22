import XCTest

/// Asking a computer's AI for a change, and your own buttons, widgets, gestures and scripts. The test plays the computer: it reads the
/// phone's file in the sync folder and writes its answer and the settings.
@MainActor final class CustomizeTests: Walk {
    private var folder: URL { phoneFiles[0].deletingLastPathComponent().deletingLastPathComponent() }
    private var asks: [[String: Any]] {
        phoneFiles.compactMap { try? JSONSerialization.jsonObject(with: Data(contentsOf: $0)) as? [String: Any] }.flatMap { $0["asks"] as? [[String: Any]] ?? [] }
    }

    private func answer(_ answers: [[String: Any]], settings: String) throws {
        let mac = folder.appending(path: "devices/0123456789ab.json"), base = try String(contentsOf: URL(filePath: env["SYNC"]!).appending(path: "config.yaml"), encoding: .utf8)
        try Data((base + settings).utf8).write(to: folder.appending(path: "config.yaml"))
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: mac)) as! [String: Any]
        json["answers"] = answers
        try JSONSerialization.data(withJSONObject: json).write(to: mac, options: .atomic)
    }

    private func type(_ text: String) {
        app.buttons["search"].firstMatch.tap()
        go(text)
    }

    func testAskSeeItAndTakeItBack() async throws {
        more["VALERIE_ASK_UNSEALED"] = "1"
        let site = try await Site(main: "<meta name=viewport content='width=device-width'><title>First</title><p>The first page</p>")
        try launch("ask", open: [site.address + "/"], undoStays: 12, demo: { _ in })
        wait(app.webViews.staticTexts["The first page"], 40)
        wait(app.buttons["Reload"])
        until("the phone never synced", 20) { !self.phoneFiles.isEmpty }
        type("!no reload button, please")
        wait(app.staticTexts["Sent to your computer"])
        until("the request isn’t in the phone’s file", 20) { self.asks.count == 1 }
        let ask = asks[0], id = ask["id"] as! String
        check(ask["text"] as? String == "no reload button, please" && (ask["context"] as? String)?.contains("in the space Personal") == true, "it says \(ask)")

        try answer([["id": id, "at": 1, "state": "done", "text": "The reload button is gone.", "undo": true]],
                   settings: "mobile: { bar: { reload_button: false }, buttons: [{ name: Second, icon: star, in: [bar, menu], do: { open: \"\(site.address)/two\", in: this_tab } }] }\n")
        wait(app.staticTexts["The reload button is gone."], 25)
        shot("ask-done")
        check(!app.buttons["Reload"].firstMatch.isHittable, "the reload button is still there")
        app.buttons["Undo"].tap()
        until("the undo isn’t in the phone’s file", 20) { self.asks.contains { $0["undo"] as? String == id } }
        check(!asks.contains { $0["id"] as? String == id }, "the answered request is still open")

        // The new button works, and holding a control asks about that one.
        app.buttons["own-button"].firstMatch.tap()
        wait(app.webViews.staticTexts["The second page"])
        app.buttons["own-button"].firstMatch.press(forDuration: 1.2)
        wait(app.buttons["Change This…"])
        app.buttons["Change This…"].tap()
        wait(app.staticTexts["my button “Second” in the bar"])
        let field = app.textFields["ask-text"].exists ? app.textFields["ask-text"] : app.textViews["ask-text"]
        wait(field)
        field.tap()
        field.typeText("A heart instead")
        shot("ask-sheet")
        app.buttons["ask-send"].tap()
        until("the second request isn’t in the file", 20) { self.asks.contains { ($0["about"] as? String)?.contains("Second") == true } }
        wait(app.buttons["Cancel"])
        settle()
        shot("ask-waiting")
        app.buttons["Cancel"].firstMatch.tap()
        until("it isn’t called off", 20) { self.asks.contains { $0["text"] as? String == "A heart instead" && $0["cancelled"] as? Bool == true } }
    }

    func testOwnScriptsWaitForYourOK() async throws {
        let page = "<meta name=viewport content='width=device-width'><meta http-equiv=Content-Security-Policy content=\"default-src 'none'; style-src 'none'\"><title>First</title><p>The first page</p><p id=ad>An ad</p><p id=x>Before</p><div>\(String(repeating: "<p>More words</p>", count: 80))</div>"
        let site = try await Site(main: page, more: ["/other": "<p>Other</p>"])
        try launch("own", synced: false, open: [site.address + "/"], settings: """
        mobile:
          gestures: { three_finger_tap: Change it }
          buttons:
            - { name: Change it, icon: "🌵", in: [bar], do: { script: "document.querySelector('#x').textContent = 'By my button'" } }
          scripts:
            - { name: No ads, sites: [127.0.0.1], css: "#ad { display: none }", js: "const p = document.createElement('p'); p.textContent = 'By my script'; document.body.prepend(p)" }
            - { name: Elsewhere, sites: [example.com], css: "p { display: none }" }
        """)
        wait(app.webViews.staticTexts["The first page"], 40)
        check(app.webViews.staticTexts["An ad"].exists && !app.webViews.staticTexts["By my script"].exists, "a script ran without an OK")
        app.buttons["Change it"].tap()
        wait(app.staticTexts["“Change it” needs your OK first"])
        check(!app.webViews.staticTexts["By my button"].exists, "the button's script ran without an OK")
        app.buttons["Show"].tap()
        wait(app.switches["allow-code"].firstMatch)
        settle()
        shot("own-allow")
        for name in ["No ads", "Elsewhere", "Change it"] {
            let s = app.switches.matching(NSPredicate(format: "identifier == 'allow-code' AND label BEGINSWITH %@", name)).firstMatch
            for _ in 0..<4 where !s.exists || !s.isHittable { app.swipeUp(velocity: .slow); settle(0.5) }
            s.at(0.9, 0.5).tap()
            settle(0.8)
        }
        app.buttons["Done"].tap()
        wait(app.webViews.staticTexts["By my script"])
        check(app.webViews.staticTexts["The first page"].exists && !app.webViews.staticTexts["An ad"].exists, "the CSS isn’t right")
        // Three fingers do what the button does.
        let m = app.windows.firstMatch.frame
        fingers([-60, 0, 60].map { [(CGPoint(x: m.midX + $0, y: m.midY), 0.05)] })
        wait(app.webViews.staticTexts["By my button"])
        shot("own-page")
    }

    func testOwnStartPage() throws {
        try launch("ownstart", synced: false, space: "Mobile", settings: """
        mobile:
          widgets:
            - { name: Today, text: "{weekday}, {date}" }
            - { name: Reading, links: [{ name: A page, url: "https://example.com" }] }
            - { name: Mine, html: "<b style='color:var(--accent)'>From my widget</b>", height: 60 }
          buttons:
            - { name: Go private, icon: eye.slash, in: [start], do: new_private_window }
            - { name: Work out, icon: "🏃", in: [start], do: { copy: "run" } }
        """)
        wait(app.staticTexts["Today"])
        check(app.buttons["A page"].exists && app.buttons["Work out"].exists, "something isn’t on the start page")
        shot("own-start")
        app.buttons["Needs your OK"].tap()
        wait(app.switches["allow-code"].firstMatch)
        app.switches["allow-code"].firstMatch.at(0.9, 0.5).tap()
        app.buttons["Done"].tap()
        wait(app.webViews.staticTexts["From my widget"])
        settle()
        shot("own-start-allowed")
        app.buttons["Work out"].tap()
        wait(app.staticTexts["Copied"])
        // By name in the search field.
        app.buttons["search"].firstMatch.tap()
        wait(app.textFields["address"])
        app.textFields["address"].typeText("go priv")
        let found = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Go private' AND identifier IN {'result', 'best-result'}")).firstMatch
        wait(found)
        found.tap()
        until("the button didn’t run") { self.currentSpace == "Private" }
    }
}
