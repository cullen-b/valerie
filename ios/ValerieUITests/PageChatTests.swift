import XCTest

/// Asking about the page that's open. There's no model in a simulator, so a stand-in says the line of the page that has most of the
/// question's words (VALERIE_MODEL).
@MainActor final class PageChatTests: Walk {
    private var site: Site!

    private func begin(model: String = "ready", settings: String? = nil) async throws {
        let filler = String(repeating: "The path winds on past stones and grass. ", count: 20)
        let chapters = (1...40).map { "<h2>Chapter \($0)</h2><p>\($0 == 31 ? "Tents need a permit from the ranger." : $0 == 12 ? "The parking lot costs $14." : "")</p><p>\(filler)</p>" }.joined()
        site = try await Site(main: "<meta name=viewport content='width=device-width'><title>The Valley</title><body style='font:20px system-ui'><article><h1>The Valley</h1>\(chapters)</article>")
        more["VALERIE_MODEL"] = model
        try launch("chat", synced: false, open: [site.address + "/"], settings: settings)
        until("the page didn’t open", 40) { self.app.webViews.staticTexts["The Valley"].exists }
        settle(1.5)
    }

    private func tools() {
        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1'")).firstMatch.tap()
        wait(app.textFields["address"])
        app.buttons["Tools"].tap()
        wait(app.navigationBars["Page Tools"])
        settle(1)
    }

    private func ask(_ question: String) {
        app.textFields["chat-text"].tap()
        app.textFields["chat-text"].typeText(question)
        app.buttons["chat-ask"].tap()
    }

    func testAskFollowUpAndStop() async throws {
        try await begin()
        tools()
        app.buttons["Ask About This Page"].tap()
        wait(app.textFields["chat-text"])
        check(app.buttons["Summarize"].exists && app.buttons["Key Points"].exists, "no suggestions")
        settle()
        shot("chat-begin")
        ask("Which permit for tents?")
        let answers = app.staticTexts.matching(identifier: "answer")
        until("no answer", 20) { answers.firstMatch.exists && answers.firstMatch.label == "Tents need a permit from the ranger." }
        wait(app.staticTexts["missed"])
        wait(app.buttons["copy-answer"])
        settle()
        shot("chat-answer")
        ask("And the parking lot?")
        until("the follow-up forgot the question before", 20) { answers.allElementsBoundByIndex.last?.label == "After “Which permit for tents?”: The parking lot costs $14." }
        ask("Read me everything")
        wait(app.buttons["chat-stop"])
        until("nothing is written", 20) { (answers.allElementsBoundByIndex.last?.label.count ?? 0) > 20 && answers.allElementsBoundByIndex.last?.label.hasPrefix("After") == false }
        app.buttons["chat-stop"].tap()
        wait(app.staticTexts["Stopped"])
        let said = answers.allElementsBoundByIndex.last?.label
        settle(1.5)
        check(answers.allElementsBoundByIndex.last?.label == said, "it went on writing")
        check(app.buttons["chat-ask"].exists, "no way to ask again")
        shot("chat-stopped")
        // Nothing of it is there the next time.
        app.buttons["Done"].firstMatch.tap()
        settle(1)
        tools()
        app.buttons["Ask About This Page"].tap()
        wait(app.textFields["chat-text"])
        check(!answers.firstMatch.exists, "the last chat was kept")
    }

    /// Through the framework that nothing links, to the model that a simulator borrows from its Mac if that has one.
    func testTheRealModel() async throws {
        try await begin(model: "real")
        tools()
        app.buttons["Ask About This Page"].tap()
        let field = app.textFields["chat-text"], note = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'doesn’t have Apple’s model' OR label CONTAINS 'Turn on Apple Intelligence' OR label CONTAINS 'still downloading'")).firstMatch
        until("the sheet never said whether there’s a model", 60) { field.exists || note.exists }
        guard field.exists else { throw XCTSkip("no model here: \(note.label)") }
        ask("How much does parking cost?")
        let answers = app.staticTexts.matching(identifier: "answer")
        until("the model didn’t find the price", 120) { self.app.buttons["copy-answer"].exists && answers.firstMatch.label.contains("14") }
        shot("chat-real")
        app.buttons["Summarize"].tap()
        let reading = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Reading part'")).firstMatch
        wait(reading, 30)
        app.buttons["chat-stop"].tap()
        wait(app.staticTexts["Stopped"])
        ask("Who won the World Cup in 2022?")
        // The list only has the rows near the last question.
        until("no answer after stopping", 120) { self.app.staticTexts["Who won the World Cup in 2022?"].exists && self.app.buttons["copy-answer"].exists && self.app.buttons["chat-ask"].exists }
        check(answers.allElementsBoundByIndex.last?.label.contains("Argentina") == false, "it answered from somewhere else than the page")
        shot("chat-real-none")
    }

    func testWhereThereIsNoModel() async throws {
        try await begin(model: "off")
        tools()
        app.buttons["Ask About This Page"].tap()
        wait(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Turn on Apple Intelligence'")).firstMatch)
        check(!app.textFields["chat-text"].exists, "it takes questions without a model")
        shot("chat-off")
        app.terminate()
        try await begin(settings: "mobile: {ask_page: false}")
        tools()
        check(!app.buttons["Ask About This Page"].exists && app.buttons["Reader"].exists, "it’s offered though the settings say no")
    }
}
import XCTest

/// Asking about the page that's open. There's no model in a simulator, so a stand-in says the line of the page that has most of the
/// question's words (VALERIE_MODEL).
@MainActor final class PageChatTests: Walk {
    private var site: Site!

    private func begin(model: String = "ready", settings: String? = nil) async throws {
        let filler = String(repeating: "The path winds on past stones and grass. ", count: 20)
        let chapters = (1...40).map { "<h2>Chapter \($0)</h2><p>\($0 == 31 ? "Tents need a permit from the ranger." : $0 == 12 ? "The parking lot costs $14." : "")</p><p>\(filler)</p>" }.joined()
        site = try await Site(main: "<meta name=viewport content='width=device-width'><title>The Valley</title><body style='font:20px system-ui'><article><h1>The Valley</h1>\(chapters)</article>")
        more["VALERIE_MODEL"] = model
        try launch("chat", synced: false, open: [site.address + "/"], settings: settings)
        until("the page didn’t open", 40) { self.app.webViews.staticTexts["The Valley"].exists }
        settle(1.5)
    }

    private func tools() {
        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1'")).firstMatch.tap()
        wait(app.textFields["address"])
        app.buttons["Tools"].tap()
        wait(app.navigationBars["Page Tools"])
        settle(1)
    }

    private func ask(_ question: String) {
        app.textFields["chat-text"].tap()
        app.textFields["chat-text"].typeText(question)
        app.buttons["chat-ask"].tap()
    }

    func testAskFollowUpAndStop() async throws {
        try await begin()
        tools()
        app.buttons["Ask About This Page"].tap()
        wait(app.textFields["chat-text"])
        check(app.buttons["Summarize"].exists && app.buttons["Key Points"].exists, "no suggestions")
        settle()
        shot("chat-begin")
        ask("Which permit for tents?")
        let answers = app.staticTexts.matching(identifier: "answer")
        until("no answer", 20) { answers.firstMatch.exists && answers.firstMatch.label == "Tents need a permit from the ranger." }
        wait(app.staticTexts["missed"])
        wait(app.buttons["copy-answer"])
        settle()
        shot("chat-answer")
        ask("And the parking lot?")
        until("the follow-up forgot the question before", 20) { answers.allElementsBoundByIndex.last?.label == "After “Which permit for tents?”: The parking lot costs $14." }
        ask("Read me everything")
        wait(app.buttons["chat-stop"])
        until("nothing is written", 20) { (answers.allElementsBoundByIndex.last?.label.count ?? 0) > 20 && answers.allElementsBoundByIndex.last?.label.hasPrefix("After") == false }
        app.buttons["chat-stop"].tap()
        wait(app.staticTexts["Stopped"])
        let said = answers.allElementsBoundByIndex.last?.label
        settle(1.5)
        check(answers.allElementsBoundByIndex.last?.label == said, "it went on writing")
        check(app.buttons["chat-ask"].exists, "no way to ask again")
        shot("chat-stopped")
        // Nothing of it is there the next time.
        app.buttons["Done"].firstMatch.tap()
        settle(1)
        tools()
        app.buttons["Ask About This Page"].tap()
        wait(app.textFields["chat-text"])
        check(!answers.firstMatch.exists, "the last chat was kept")
    }

    /// Through the framework that nothing links, to the model that a simulator borrows from its Mac if that has one.
    func testTheRealModel() async throws {
        try await begin(model: "real")
        tools()
        app.buttons["Ask About This Page"].tap()
        let field = app.textFields["chat-text"], note = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'doesn’t have Apple’s model' OR label CONTAINS 'Turn on Apple Intelligence' OR label CONTAINS 'still downloading'")).firstMatch
        until("the sheet never said whether there’s a model", 60) { field.exists || note.exists }
        guard field.exists else { throw XCTSkip("no model here: \(note.label)") }
        ask("How much does parking cost?")
        let answers = app.staticTexts.matching(identifier: "answer")
        until("the model didn’t find the price", 120) { self.app.buttons["copy-answer"].exists && answers.firstMatch.label.contains("14") }
        shot("chat-real")
        app.buttons["Summarize"].tap()
        let reading = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Reading part'")).firstMatch
        wait(reading, 30)
        app.buttons["chat-stop"].tap()
        wait(app.staticTexts["Stopped"])
        ask("Who won the World Cup in 2022?")
        until("no answer after stopping", 120) { self.app.buttons.matching(identifier: "copy-answer").count == 2 }
        check(answers.allElementsBoundByIndex.last?.label.contains("Argentina") == false, "it answered from somewhere else than the page")
        shot("chat-real-none")
    }

    func testWhereThereIsNoModel() async throws {
        try await begin(model: "off")
        tools()
        app.buttons["Ask About This Page"].tap()
        wait(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Turn on Apple Intelligence'")).firstMatch)
        check(!app.textFields["chat-text"].exists, "it takes questions without a model")
        shot("chat-off")
        app.terminate()
        try await begin(settings: "mobile: {ask_page: false}")
        tools()
        check(!app.buttons["Ask About This Page"].exists && app.buttons["Reader"].exists, "it’s offered though the settings say no")
    }
}
