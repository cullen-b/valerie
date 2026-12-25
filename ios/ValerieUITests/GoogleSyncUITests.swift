import XCTest

/// Google is only offered to an app that has a client ID. Google's own page isn't opened here.
@MainActor final class GoogleSyncUITests: Walk {
    func testOfferedWithAClientID() throws {
        more["VALERIE_GOOGLE_CLIENT_ID"] = "1-test.apps.googleusercontent.com"
        try launch("google", synced: false)
        openAllSettings()
        reveal("Set Up Sync")
        row("Set Up Sync").tap()
        wait(app.buttons["Sync Through Google Drive"])
        settle()
        shot("google-ways")
        app.buttons["Sync Through Google Drive"].tap()
        wait(app.buttons["Sign In With Google"])
        settle()
        shot("google-sign-in")
        app.buttons["Sync Another Way"].tap()
        wait(app.buttons["Sync Through GitHub"])
    }

    func testNotOfferedWithoutOne() throws {
        more["VALERIE_GOOGLE_CLIENT_ID"] = ""
        try launch("google", synced: false)
        openAllSettings()
        reveal("Set Up Sync")
        row("Set Up Sync").tap()
        wait(app.buttons["Sign In With GitHub"])
        check(!app.buttons["Sync Through Google Drive"].exists, "Google is offered without a client ID")
    }
}
