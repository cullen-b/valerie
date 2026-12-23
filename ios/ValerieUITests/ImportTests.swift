import XCTest

/// Taking along what another browser had: a .zip as Safari makes it, picked, looked at and brought in.
@MainActor final class ImportTests: Walk {
    private func zip() throws -> URL {
        let files = [
            // Safari names them in your language.
            "Lesezeichen.html": """
            <!DOCTYPE NETSCAPE-Bookmark-file-1><HTML><Title>Lesezeichen</Title>
            <DT><H3 FOLDED>Kochen</H3><DL><p><DT><A HREF="https://soup.example/">Soup &amp; Bread</A><DT><A HREF="https://cake.example/">Cake</A></DL><p>
            <DT><H3 FOLDED id="com.apple.ReadingList">Leseliste</H3><DL><p><DT><A HREF="https://long.example/">A long read</A></DL><p></HTML>
            """,
            "Verlauf.json": #"{"metadata": {"data_type": "history"}, "history": [{"url": "https://was.example/", "title": "Where I was", "time_usec": 1766000000000000, "visits_count": 2}]}"#,
            "Passwoerter.csv": "Title,URL,Username,Password,Notes,OTPAuth\nShop,https://shop.example/,sam,a-secret,,otpauth://totp?secret=AA\nApp,,sam,b-secret,,\n",
            "Zahlungskarten.json": #"{"metadata": {"data_type": "payment_cards"}, "payment_cards": []}"#,
        ]
        let folder = FileManager.default.temporaryDirectory.appending(path: "export-\(UUID().uuidString)/Safari Export"), to = folder.deletingLastPathComponent().appending(path: "export.zip")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in files { try Data(text.utf8).write(to: folder.appending(path: name)) }
        var trouble: NSError?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &trouble) { try? FileManager.default.copyItem(at: $0, to: to) }
        if let trouble { throw trouble }
        return to
    }

    private func openImport() {
        openAllSettings()
        let row = app.buttons["Import from Another Browser"], screen = app.windows.firstMatch
        for _ in 0..<5 where !(row.exists && row.isHittable) { screen.at(0.5, 0.8).press(forDuration: 0.05, thenDragTo: screen.at(0.5, 0.4)); settle() }
        row.tap()
        wait(app.buttons["import-choose"])
        settle()
    }

    private func added(_ name: String, _ count: Int) -> Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND (label CONTAINS %@ OR value CONTAINS %@)", name, "\(count)", "\(count)")).firstMatch.exists
            || app.staticTexts[name].exists && app.staticTexts["\(count)"].exists
    }

    func testBringsWhatSafariHad() throws {
        more["VALERIE_IMPORT"] = try zip().path
        more["VALERIE_LOCK"] = "1"
        try launch("import", synced: false)
        openImport()
        shot("import-start")
        app.buttons["import-choose"].tap()
        wait(app.buttons["import-go"])
        settle()
        shot("import-choices")
        for name in ["Bookmarks", "Reading List", "History", "Passwords"] {
            check(app.switches.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch.exists, "\(name) isn’t offered")
        }
        app.buttons["import-go"].tap()
        until("nothing came in") { self.app.staticTexts["Good to Know"].exists }
        settle()
        shot("import-result")
        check(added("Bookmarks", 2) && added("Passwords", 1), "the numbers are off")

        // Back in Settings, all of it is where it belongs.
        app.navigationBars["Import"].buttons.firstMatch.tap()
        wait(app.navigationBars["Settings"])
        settle()
        let history = app.buttons["History"], screen = app.windows.firstMatch
        for _ in 0..<4 where !(history.exists && history.isHittable) { screen.at(0.5, 0.45).press(forDuration: 0.05, thenDragTo: screen.at(0.5, 0.8)); settle() }
        history.tap()
        wait(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Where I was'")).firstMatch)
        app.navigationBars["History"].buttons["Settings"].firstMatch.tap()
        wait(app.buttons["Passwords"])
        settle()
        app.buttons["Passwords"].tap()
        wait(app.buttons.matching(NSPredicate(format: "label CONTAINS 'shop.example'")).firstMatch)
        app.navigationBars["Passwords"].buttons["Settings"].firstMatch.tap()
        wait(app.buttons["Done"].firstMatch)
        app.buttons["Done"].firstMatch.tap()
        settle()
        openTabs()
        let folder = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Imported Bookmarks'")).firstMatch
        wait(folder)
        shot("import-folder")
        folder.tap()
        wait(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Kochen'")).firstMatch)
        shot("import-folder-open")
    }

    func testSaysWhatIsWrong() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "diary-\(UUID().uuidString).csv")
        try Data("Dear diary\n".utf8).write(to: file)
        more["VALERIE_IMPORT"] = file.path
        try launch("import-wrong", synced: false)
        openImport()
        app.buttons["import-choose"].tap()
        until("it doesn’t say what’s wrong") { self.app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'no bookmarks, passwords or history'")).firstMatch.exists }
        shot("import-wrong")
    }
}
