import XCTest

/// Sending a tab to a computer and getting one from it. The test plays the computer: it reads the phone's file in the sync folder and
/// writes the computer's.
@MainActor final class SendTabTests: Walk {
    private func file(_ url: URL) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]) ?? [:] }
    private var mine: [String: Any] { phoneFiles.first.map(file) ?? [:] }
    private var sent: [[String: Any]] { mine["sent"] as? [[String: Any]] ?? [] }

    func testSendAndReceive() async throws {
        more["VALERIE_ASK_UNSEALED"] = "1"
        let phone = "<meta name=viewport content='width=device-width'>"
        let site = try await Site(main: phone + "<title>First</title><p>The first page</p>", more: ["/two": phone + "<title>Second</title><p>The second page</p>"])
        try launch("send", open: [site.address + "/"], undoStays: 12, demo: { $0["takes_tabs"] = true })
        wait(app.webViews.staticTexts["The first page"], 40)
        until("the phone doesn’t say that it takes tabs", 20) { self.mine["takes_tabs"] as? Bool == true }
        check(sent.isEmpty, "something was sent: \(sent)")

        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1' OR label CONTAINS 'First'")).firstMatch.press(forDuration: 1)
        wait(app.buttons["Send to Another Device…"])
        app.buttons["Send to Another Device…"].tap()
        let mac = app.buttons["send-to"].firstMatch
        wait(mac)
        check(mac.label.contains("Studio Mac") && mac.isEnabled, "it says \(mac.label)")
        settle()
        shot("send-tab")
        mac.tap()
        wait(app.staticTexts["Sent to Studio Mac"])
        shot("send-done")
        check(sent.count == 1 && sent[0]["to"] as? String == "0123456789ab" && sent[0]["url"] as? String == site.address + "/" && sent[0]["title"] as? String == "First", "the file says \(sent)")

        // The computer sends one back while the phone is elsewhere.
        let theirs = phoneFiles[0].deletingLastPathComponent().appending(path: "0123456789ab.json")
        var json = file(theirs)
        json["sent"] = [["id": "from-the-mac", "to": mine["id"] as! String, "url": site.address + "/two", "title": "Second", "at": 1]]
        try JSONSerialization.data(withJSONObject: json).write(to: theirs, options: .atomic)
        XCUIDevice.shared.press(.home)
        settle(2)
        app.activate()
        wait(app.staticTexts["From Studio Mac: Second"], 25)
        shot("tab-came")
        check(app.webViews.staticTexts["The first page"].exists && !site.asked.contains { $0.path == "/two" }, "it opened in front, or loaded: \(site.asked)")
        app.buttons["Open"].tap()
        wait(app.webViews.staticTexts["The second page"])

        // It came once, also after the app starts again.
        settle(2)
        try launch("send", fresh: false, undoStays: 12)
        settle(6)
        openTabs()
        let rows = app.collectionViews.buttons.matching(NSPredicate(format: "label CONTAINS 'Second' AND NOT identifier IN {'close-tab', 'swipe-close', 'swipe-keep'}"))
        check(rows.count == 1, "\(rows.count) tabs of one")
        shot("tab-once")

        // One comes in the background, and the system stops the app before you're back: the next start still tells you.
        json["sent"] = [["id": "while-away", "to": mine["id"] as! String, "url": site.address + "/two", "title": "", "at": 2]]
        try JSONSerialization.data(withJSONObject: json).write(to: theirs, options: .atomic)
        XCUIDevice.shared.press(.home)
        settle(6)
        app.terminate()
        json["sent"] = nil
        try JSONSerialization.data(withJSONObject: json).write(to: theirs, options: .atomic)
        try launch("send", fresh: false, undoStays: 12)
        wait(app.staticTexts["Tab from Studio Mac"], 25)
        shot("tab-came-at-launch")
    }
}
import XCTest

/// Sending a tab to a computer and getting one from it. The test plays the computer: it reads the phone's file in the sync folder and
/// writes the computer's.
@MainActor final class SendTabTests: Walk {
    private func file(_ url: URL) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]) ?? [:] }
    private var mine: [String: Any] { phoneFiles.first.map(file) ?? [:] }
    private var sent: [[String: Any]] { mine["sent"] as? [[String: Any]] ?? [] }

    func testSendAndReceive() async throws {
        more["VALERIE_ASK_UNSEALED"] = "1"
        let phone = "<meta name=viewport content='width=device-width'>"
        let site = try await Site(main: phone + "<title>First</title><p>The first page</p>", more: ["/two": phone + "<title>Second</title><p>The second page</p>"])
        try launch("send", open: [site.address + "/"], undoStays: 12, demo: { $0["takes_tabs"] = true })
        wait(app.webViews.staticTexts["The first page"], 40)
        until("the phone doesn’t say that it takes tabs", 20) { self.mine["takes_tabs"] as? Bool == true }
        check(sent.isEmpty, "something was sent: \(sent)")

        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1' OR label CONTAINS 'First'")).firstMatch.press(forDuration: 1)
        wait(app.buttons["Send to Another Device…"])
        app.buttons["Send to Another Device…"].tap()
        let mac = app.buttons["send-to"].firstMatch
        wait(mac)
        check(mac.label.contains("Studio Mac") && mac.isEnabled, "it says \(mac.label)")
        settle()
        shot("send-tab")
        mac.tap()
        wait(app.staticTexts["Sent to Studio Mac"])
        shot("send-done")
        check(sent.count == 1 && sent[0]["to"] as? String == "0123456789ab" && sent[0]["url"] as? String == site.address + "/" && sent[0]["title"] as? String == "First", "the file says \(sent)")

        // The computer sends one back while the phone is elsewhere.
        let theirs = phoneFiles[0].deletingLastPathComponent().appending(path: "0123456789ab.json")
        var json = file(theirs)
        json["sent"] = [["id": "from-the-mac", "to": mine["id"] as! String, "url": site.address + "/two", "title": "Second", "at": 1]]
        try JSONSerialization.data(withJSONObject: json).write(to: theirs, options: .atomic)
        XCUIDevice.shared.press(.home)
        settle(2)
        app.activate()
        wait(app.staticTexts["From Studio Mac: Second"], 25)
        shot("tab-came")
        check(app.webViews.staticTexts["The first page"].exists && !site.asked.contains { $0.path == "/two" }, "it opened in front, or loaded: \(site.asked)")
        app.buttons["Open"].tap()
        wait(app.webViews.staticTexts["The second page"])

        // It came once, also after the app starts again.
        settle(2)
        try launch("send", fresh: false, undoStays: 12)
        settle(6)
        openTabs()
        let rows = app.collectionViews.buttons.matching(NSPredicate(format: "label CONTAINS 'Second' AND NOT identifier IN {'close-tab', 'swipe-close', 'swipe-keep'}"))
        check(rows.count == 1, "\(rows.count) tabs of one")
        shot("tab-once")
    }
}
