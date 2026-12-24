import XCTest

/// Another color or drawing for the app's icon. The system says that it changed; the tap on its OK belongs to the test.
@MainActor final class IconTests: Walk {
    func testPicksAnotherIcon() throws {
        try launch("icon", synced: false)
        openAllSettings()
        let row = app.buttons["App Icon"], screen = app.windows.firstMatch
        for _ in 0..<5 where !(row.exists && row.isHittable) { screen.at(0.5, 0.8).press(forDuration: 0.05, thenDragTo: screen.at(0.5, 0.4)); settle() }
        row.tap()
        wait(app.buttons["icon-Paper"])
        settle()
        func pick(_ name: String) {
            app.buttons["icon-\(name)"].tap()
            // The system's alert can take over 10 seconds on a new simulator, and it belongs to the Home Screen or to the app.
            let places = [XCUIApplication(bundleIdentifier: "com.apple.springboard"), app!]
            for i in 0..<24 {
                let ok = places[i % 2].alerts.buttons["OK"]
                if ok.waitForExistence(timeout: 1) { ok.tap(); break }
            }
            until("\(name) isn’t chosen") { self.app.buttons["icon-\(name)"].isSelected }
            settle()
        }
        if !app.buttons["icon-Night"].isSelected { pick("Night") }
        shot("icon-list")
        pick("Paper")
        shot("icon-paper")
        pick("Space")
        shot("icon-space")
        pick("Night")
        check(!app.buttons["icon-Paper"].isSelected, "two are chosen")
    }
}
