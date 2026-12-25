import XCTest

/// The app in other languages: that its words come from the catalog, with a picture of each screen for somebody to read.
@MainActor final class LanguageTests: Walk {
    func testGerman() throws { try look("de", settings: "Einstellungen") }
    func testJapanese() throws { try look("ja", settings: "設定") }
    func testChinese() throws { try look("zh-Hans", settings: "设置") }

    private func look(_ language: String, settings: String) throws {
        let speaks = ["-AppleLanguages", "(\(language))"]
        try launch(language + "-setup", welcomed: false, synced: false, arguments: speaks)
        wait(app.buttons["clean-up"], 40)
        settle()
        shot(language + "-welcome")
        app.buttons["clean-up"].tap()
        for n in 1...6 {
            settle(1.5)
            shot("\(language)-setup-\(n)")
            guard let b = [app.buttons["setup-skip"], app.buttons["setup-next"]].first(where: \.exists) else { break }
            if b.isHittable { b.tap() } else { app.swipeUp() }
        }

        try launch(language, arguments: speaks)
        wait(app.buttons["Wikipedia"].exists ? app.buttons["Wikipedia"] : app.buttons["tabs"])
        settle(2)
        shot(language + "-start")
        openTabs()
        settle()
        shot(language + "-tabs")
        app.buttons["Wikipedia"].firstMatch.press(forDuration: 1.2)
        settle()
        shot(language + "-menu")
        point(12, 90).tap()
        settle()
        openTabs()
        let screen = app.windows.firstMatch.frame, gear = app.buttons.matching(NSPredicate(format: "label == %@", settings))
        wait(gear.firstMatch)
        gear.allElementsBoundByIndex.last { $0.frame.width > 1 && screen.contains($0.frame) }?.tap()
        wait(app.navigationBars[settings])
        for n in 1...5 {
            settle()
            shot("\(language)-settings-\(n)")
            app.swipeUp()
        }
    }
}
