import XCTest

/// An agent on the computer asks, and you answer here. A folder stands in for iCloud, which a simulator doesn't have.
@MainActor final class AgentTests: Walk {
    private var folder: URL!

    private func ask(_ id: String, _ fields: [String: Any]) throws {
        var all: [String: Any] = ["id": id, "at": 1, "until": Int(Date().timeIntervalSince1970) + 3600, "from": "Studio Mac", "who": "Claude Code"]
        all.merge(fields) { $1 }
        try JSONSerialization.data(withJSONObject: all).write(to: folder.appending(path: "ask-" + id), options: .atomic)
    }

    private func answer(_ id: String) -> [String: Any]? {
        (try? Data(contentsOf: folder.appending(path: "answer-" + id))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    private func begin() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "agents-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        more["VALERIE_AGENT_FOLDER"] = folder.path
    }

    /// Only Done on the page itself sends the sign-in, and the tab closes after it.
    func testSigningInForAnAgent() async throws {
        try begin()
        let phone = "<meta name=viewport content='width=device-width'><body style='font:24px system-ui;padding:200px 24px'>"
        let site = try await Site(main: phone + "<p>The first page</p>", more: ["/login": phone + "<button onclick=\"document.cookie='session=from-the-phone; path=/; max-age=9999'; this.textContent='Signed in'\">Sign in</button>"])
        try ask("a1", ["note": "Please sign in, then press Done", "url": site.address + "/login"])
        try launch("agents", synced: false, open: [site.address + "/"])
        let open = app.buttons["agent-open"]
        wait(open)
        settle()
        shot("agent-1-asks")
        check(!app.buttons["agent-done"].exists, "Done is there before you were on the page")
        open.tap()
        let signIn = app.webViews.buttons["Sign in"].firstMatch
        wait(signIn)
        settle()
        signIn.tap()
        wait(app.webViews.buttons["Signed in"].firstMatch)
        shot("agent-2-page")
        app.buttons["agent-done"].tap()
        until("no answer", 10) { self.answer("a1") != nil }
        let a = answer("a1")!, cookies = a["cookies"] as? [[String: Any]] ?? []
        check(a["done"] as? Bool == true && cookies.contains { $0["name"] as? String == "session" && $0["value"] as? String == "from-the-phone" }, "the sign-in didn’t come along")
        until("the page didn’t close", 10) { self.app.webViews.staticTexts["The first page"].exists && !open.exists }
        shot("agent-3-sent")
    }

    /// A pick sends no sign-in, and what's answered at the computer goes away here.
    func testPickingForAnAgent() async throws {
        try begin()
        try ask("b1", ["note": "Which plan should I choose?", "choices": ["Free plan", "Pro plan"], "url": "https://example.com/plans"])
        try launch("agents-pick", synced: false)
        let pro = app.buttons["Pro plan"]
        wait(pro)
        settle()
        shot("agent-4-choices")
        pro.tap()
        until("no answer", 10) { self.answer("b1") != nil }
        check(answer("b1")?["choice"] as? String == "Pro plan" && (answer("b1")?["cookies"] as? [Any])?.isEmpty == true, "not just the pick: \(answer("b1") ?? [:])")
        until("the card stayed") { !pro.exists }
        try FileManager.default.removeItem(at: folder.appending(path: "ask-b1"))
        try ask("b2", ["note": "Tell me when you’re ready"])
        XCUIDevice.shared.press(.home)
        app.activate()
        let done = app.buttons["agent-done"]
        wait(done)
        try FileManager.default.removeItem(at: folder.appending(path: "ask-b2"))
        until("one that was answered at the computer stayed", 25) { !done.exists }
    }
}
