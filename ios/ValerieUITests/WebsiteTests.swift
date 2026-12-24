import XCTest

/// The link at the very bottom of Settings opens Valerie's website in Valerie.
@MainActor final class WebsiteTests: Walk {
    func testLinkAtTheBottomOfSettings() throws {
        try launch("website", synced: false)
        openAllSettings()
        let link = app.descendants(matching: .any)["website-link"].firstMatch, screen = app.windows.firstMatch
        for _ in 0..<7 where !(link.exists && link.isHittable) { screen.at(0.5, 0.8).press(forDuration: 0.05, thenDragTo: screen.at(0.5, 0.3)); settle() }
        wait(link)
        shot("website-link")
        link.tap()
        until("Settings stays open") { !self.app.navigationBars["Settings"].exists }
    }
}
