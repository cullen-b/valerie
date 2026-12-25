import XCTest

/// Making, naming, changing, moving and removing spaces on the phone.
@MainActor final class SpacesTests: Walk {
    private let quiet = "mobile: { tour: false }"

    private func space(_ name: String) -> XCUIElement { app.buttons["space-" + name] }

    /// The name above the tabs you see: the other spaces' lists have one too.
    private var title: XCUIElement {
        let all = app.descendants(matching: .any).matching(identifier: "space-title"), screen = app.windows.firstMatch.frame
        return all.allElementsBoundByIndex.first { screen.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) } ?? all.firstMatch
    }

    /// Near its start, where the words are: the middle also belongs to the sheet's grip.
    private func holdTitle() { title.at(0.12, 0.4).press(forDuration: 0.9) }

    private func openSpaces() {
        openAllSettings()
        pageSwitch(app.buttons["Spaces"].firstMatch)
        app.buttons["Spaces"].firstMatch.tap()
        wait(app.navigationBars["Spaces"])
        settle()
    }

    private func replace(_ field: XCUIElement, with text: String) {
        wait(field)
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: (field.value as? String)?.count ?? 0) + text)
    }

    private func answer(_ alert: String, _ name: String?, _ button: String) {
        wait(app.alerts[alert])
        if let name { replace(app.alerts[alert].textFields.firstMatch, with: name) }
        app.alerts[alert].buttons[button].tap()
        settle()
    }

    /// Settings, Spaces: a new one with an icon and a color, another order, a new name, one less, and all of it is still there after a restart.
    func testSpacesInSettings() throws {
        try launch("spaces", synced: false, space: nil, settings: quiet)
        openSpaces()
        shot("spaces-list")
        app.buttons["new-space"].tap()
        answer("New Space", "work", "Add")
        shot("spaces-taken")
        check(app.alerts["New Space"].staticTexts["There’s already a space called “work”."].exists, "it doesn’t say that the name is taken")
        answer("New Space", "Trips", "Add")
        wait(app.navigationBars["Trips"])
        shot("spaces-editor")
        app.buttons["color-ocean"].tap()
        until("Ocean wasn’t picked") { self.app.buttons["color-ocean"].isSelected }
        let icon = app.buttons["icon-🧳"]
        for _ in 0..<4 where !(icon.exists && icon.isHittable) { app.swipeUp(); settle() }
        icon.tap()
        until("the icon wasn’t picked") { icon.isSelected }
        settle()
        shot("spaces-editor-icon")
        app.navigationBars["Trips"].buttons.firstMatch.tap()
        wait(space("Trips"))
        settle()
        shot("spaces-made")
        // Up over Work, by its handle.
        let handle = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reorder' AND label CONTAINS 'Trips'")).firstMatch
        wait(handle)
        drag(handle.middle, space("Work").at(0.95, 0.2), press: 0.5, speed: 200, hold: 0.5)
        until("Trips didn’t move over Work") { self.space("Trips").frame.minY < self.space("Work").frame.minY }
        space("School").tap()
        wait(app.navigationBars["School"])
        replace(app.textFields["space-name"], with: "Class\n")
        wait(app.navigationBars["Class"])
        shot("spaces-renamed")
        let remove = app.buttons["Remove Space"]
        for _ in 0..<5 where !(remove.exists && remove.isHittable) { app.swipeUp(); settle() }
        shot("spaces-editor-end")
        remove.tap()
        // The ones below it move up, and keep their names.
        answer("Remove “Class”?", nil, "Remove Space")
        until("Class is still there") { self.space("Work").exists && !self.space("Class").exists }
        settle()
        shot("spaces-after")
        app.terminate()
        try launch("spaces", fresh: false, synced: false, space: nil, settings: quiet)
        openSpaces()
        check(space("Trips").exists && space("Work").exists && space("Personal").exists && !space("Class").exists && !space("School").exists, "the spaces aren’t what they were")
        check(space("Trips").frame.minY < space("Work").frame.minY, "the order isn’t what it was")
    }

    /// Lock the space you're in: gone from view when you come back, until it knows you. "Face ID" says yes after 8 seconds here.
    func testLock() throws {
        more["VALERIE_LOCK"] = "8"
        try launch("space-lock", synced: false, space: "Personal", settings: quiet)
        openSpaces()
        space("Personal").tap()
        let lock = app.switches["space-lock"].firstMatch
        for _ in 0..<5 where !(lock.exists && lock.isHittable) { app.swipeUp(); settle() }
        lock.switches.firstMatch.tap()
        until("the lock isn’t on", 25) { lock.value as? String == "1" }
        shot("space-lock-on")
        XCUIDevice.shared.press(.home)
        settle(2)
        app.activate()
        wait(app.buttons["unlock-space"])
        shot("space-locked")
        check(!app.navigationBars["Personal"].exists, "its page stayed over the cover")
        app.buttons["Other Tabs"].tap()
        until("it stayed in the locked space") { !self.app.buttons["unlock-space"].exists }
        app.terminate()
        try launch("space-lock", fresh: false, synced: false, space: "Personal", settings: quiet)
        until("a fresh start doesn’t hide it", 20) { self.app.buttons["unlock-space"].exists }
        until("it didn’t open", 25) { !self.app.buttons["unlock-space"].exists }
        shot("space-unlocked")
    }

    /// Holding the name above the tabs: rename, make one and be in it, and remove it again.
    func testHoldingTheName() throws {
        try launch("space-hold", synced: false, space: "Personal", settings: quiet)
        openTabs()
        holdTitle()
        wait(app.buttons["Rename…"])
        settle()
        shot("space-menu")
        app.buttons["Rename…"].tap()
        wait(app.alerts["Rename Space"])
        settle()
        shot("space-rename")
        check(app.alerts["Rename Space"].textFields.firstMatch.value as? String == "Personal", "the old name isn’t there to change")
        answer("Rename Space", "Home", "Rename")
        until("the name didn’t change") { self.title.label.contains("Home") }
        holdTitle()
        wait(app.buttons["New Space…"])
        app.buttons["New Space…"].tap()
        answer("New Space", "Trips", "Add")
        until("it isn’t in the new space") { self.title.label.contains("Trips") }
        shot("space-new")
        holdTitle()
        wait(app.buttons["Color and Icon…"])
        app.buttons["Color and Icon…"].tap()
        wait(app.navigationBars["Trips"])
        settle()
        shot("space-sheet")
        app.navigationBars["Trips"].buttons["Done"].tap()
        settle()
        holdTitle()
        wait(app.buttons["Remove Space…"])
        app.buttons["Remove Space…"].tap()
        wait(app.alerts["Remove “Trips”?"])
        shot("space-remove")
        answer("Remove “Trips”?", nil, "Remove Space")
        until("the space is still there") { !self.title.label.contains("Trips") && !self.app.buttons["Trips"].exists }
    }

    /// The Mobile space has a name too, but it can't be removed.
    func testMobileStays() throws {
        try launch("space-mobile", synced: false, space: nil, settings: quiet)
        openTabs()
        check(title.label.contains("Mobile"), "it isn’t in the Mobile space")
        holdTitle()
        wait(app.buttons["Rename…"])
        check(!app.buttons["Remove Space…"].exists, "the Mobile space could be removed")
    }

    /// What this phone asks computers for is in its file, with the names that they know until one has answered.
    func testTellsComputers() throws {
        try launch("space-sync", space: "Work", demo: { _ in })
        openTabs()
        until("the demo’s tabs never came", 30) { self.row("crates.io").exists }
        holdTitle()
        wait(app.buttons["Rename…"])
        app.buttons["Rename…"].tap()
        answer("Rename Space", "Job", "Rename")
        until("the name didn’t change") { self.title.label.contains("Job") }
        check(row("crates.io").exists, "its tabs went away")
        var file: [String: Any] = [:]
        until("the phone’s file doesn’t say so", 30) {
            file = self.phoneFiles.first.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            return (file["space_edits"] as? [[String: Any]])?.contains { $0["kind"] as? String == "rename" && $0["name"] as? String == "Work" && $0["to"] as? String == "Job" } == true
        }
        let names = (file["spaces"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        check(names.contains("Work") && !names.contains("Job"), "the phone’s file has the new name too early: \(names)")
        // Another look at the computer’s file doesn’t bring the old space back.
        settle(4)
        check(title.label.contains("Job") && !app.buttons["Work"].exists, "the old space is back")
    }

    /// With `mobile.space_editing: false` only the colors are left.
    func testNoSpaceEditing() throws {
        try launch("space-off", synced: false, space: "Personal", settings: "mobile: { tour: false, space_editing: false }")
        openAllSettings()
        pageSwitch(app.buttons["Space Colors"].firstMatch)
        check(app.buttons["Space Colors"].exists && !app.buttons["Spaces"].exists, "Spaces is still in Settings")
    }
}
