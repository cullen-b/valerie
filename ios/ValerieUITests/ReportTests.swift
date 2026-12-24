import XCTest

/// "Report a Bug" from a shake, the search field and Settings, by email and to a pretend GitHub.
@MainActor final class ReportTests: Walk {
    private let page = "<meta name=viewport content='width=device-width'><title>First</title><p>The first page</p>"
    private var text: XCUIElement { app.textViews["report-text"].exists ? app.textViews["report-text"] : app.textFields["report-text"] }
    private var preview: String { app.staticTexts["report-preview"].label }

    /// What the Simulator's own Shake does.
    private func shake() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName("com.apple.UIKit.SimulatorShake" as CFString), nil, nil, true)
    }

    private func write(_ words: String) {
        wait(app.navigationBars["Report a Bug"])
        until("there’s no field") { self.text.exists }
        text.tap()
        text.typeText(words)
    }

    private func scroll(to e: XCUIElement) {
        let screen = app.windows.firstMatch
        for _ in 0..<5 where !(e.exists && e.isHittable) { screen.at(0.5, 0.6).press(forDuration: 0.05, thenDragTo: screen.at(0.5, 0.3)); settle() }
        wait(e)
    }

    func testShakeAndSendAnEmail() async throws {
        let site = try await Site(main: page)
        try launch("report", synced: false, open: [site.address + "/"])
        wait(app.webViews.staticTexts["The first page"], 40)
        shake()
        write("The bar jumps")
        shot("report")
        check(app.switches["report-tabs"].value as? String == "0", "the open tabs go along without being asked for")
        scroll(to: app.buttons["What will be sent"].firstMatch)
        app.buttons["What will be sent"].firstMatch.tap()
        wait(app.staticTexts["report-preview"])
        check(preview.hasPrefix("The bar jumps") && preview.contains("Page: \(site.address)/") && preview.contains("Valerie's log") && !preview.contains("Open tabs"), "it says \(preview)")
        shot("report-preview")
        app.switches["report-page"].at(0.9, 0.5).tap()
        app.switches["report-log"].at(0.9, 0.5).tap()
        settle()
        check(!preview.contains("Page:") && !preview.contains("Valerie's log"), "what’s switched off still goes along: \(preview)")
        UIPasteboard.general.items = []
        app.buttons["report-send"].tap()
        // A simulator has no email app.
        wait(app.alerts["The report wasn’t sent"])
        shot("report-no-mail")
        app.alerts.buttons["OK"].tap()
        // iOS lets a test ask whether there's text, but not read what another app copied.
        check(UIPasteboard.general.hasStrings, "the report isn’t on the clipboard")
        // It's still there after the sheet went away.
        app.buttons["Cancel"].tap()
        settle()
        shake()
        wait(app.navigationBars["Report a Bug"])
        check(text.value as? String == "The bar jumps", "the words are gone")
    }

    func testPostToGitHub() async throws {
        let site = try await Site(main: page, more: ["/repos/o/r/issues": #"{"html_url": "https://example.com/issue"}"#])
        more = ["VALERIE_GITHUB_API": site.address, "VALERIE_GITHUB_SITE": site.address, "VALERIE_GITHUB_TOKEN": "gho_test"]
        try launch("reportpost", synced: false, open: [site.address + "/"], settings: "triage: { repo: o/r }\n")
        wait(app.webViews.staticTexts["The first page"], 40)
        app.buttons["search"].firstMatch.tap()
        wait(app.textFields["address"])
        app.textFields["address"].typeText("bug")
        let found = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Report a Bug' AND identifier IN {'result', 'best-result'}")).firstMatch
        wait(found)
        shot("report-search")
        found.tap()
        write("It broke")
        app.buttons["report-send"].tap()
        wait(app.staticTexts["Report sent. Thank you!"])
        check(site.asked.contains { $0.path == "/repos/o/r/issues" }, "GitHub was asked for \(site.asked)")
    }

    func testGitHubsOwnPageWhenTheSignInCannotPost() async throws {
        let site = try await Site(main: page)
        more = ["VALERIE_GITHUB_API": site.address, "VALERIE_GITHUB_SITE": site.address, "VALERIE_GITHUB_TOKEN": "gho_test"]
        try launch("reportpage", synced: false, open: [site.address + "/"], settings: "triage: { repo: o/r }\n")
        wait(app.webViews.staticTexts["The first page"], 40)
        openAllSettings()
        scroll(to: app.buttons["Report a Bug"])
        shot("report-settings")
        app.buttons["Report a Bug"].tap()
        write("It broke")
        app.buttons["report-send"].tap()
        wait(app.alerts["The report wasn’t sent"])
        app.alerts.buttons["OK"].tap()
        wait(app.buttons["Continue"])
        app.buttons["Continue"].tap()
        until("GitHub’s page didn’t open", 20) { site.asked.contains { $0.path.hasPrefix("/o/r/issues/new?title=It+broke&body=It+broke") } }
    }
}
