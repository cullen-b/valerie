import XCTest

/// Web extensions: adding one, what it does to a page, its popup, and switching it off.
@MainActor final class ExtensionTests: Walk {
    private var site: Site!
    private var words: XCUIElementQuery { app.webViews.staticTexts }

    /// A small extension as a .zip file: a script for pages, a worker that answers it, and a popup that asks for the tab.
    private func zip() throws -> URL {
        let files = [
            "manifest.json": #"""
            {"manifest_version": 3, "name": "Tiny Test", "version": "1.0", "description": "Adds a line to the page.",
             "permissions": ["storage", "tabs"], "content_scripts": [{"matches": ["http://127.0.0.1/*"], "js": ["content.js"], "run_at": "document_end"}],
             "background": {"service_worker": "worker.js"}, "action": {"default_title": "Look at the tab", "default_popup": "popup.html"}}
            """#,
            "content.js": """
            const line = t => { const p = document.createElement('p'); p.textContent = t; document.body.append(p); };
            line('Changed by Tiny Test');
            chrome.runtime.sendMessage('hello').then(r => line('Worker says ' + r), e => line('Worker failed: ' + e));
            """,
            "worker.js": "chrome.runtime.onMessage.addListener((m, from, answer) => { answer(m + ' tab ' + (from.tab ? 'known' : 'missing')); });",
            "popup.html": "<!doctype html><meta name=viewport content='width=device-width'><body style='width:300px;font:20px system-ui'><p>Tiny popup</p><script src=popup.js></script>",
            "popup.js": """
            chrome.tabs.query({ active: true, currentWindow: true }).then(t => {
              const p = document.createElement('p'); p.textContent = 'You are on ' + (t[0] ? t[0].title : 'nothing'); document.body.append(p);
            });
            """,
        ]
        let folder = FileManager.default.temporaryDirectory.appending(path: "tiny-\(UUID().uuidString)/tiny-test"), to = folder.deletingLastPathComponent().appending(path: "tiny.zip")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in files { try Data(text.utf8).write(to: folder.appending(path: name)) }
        var trouble: NSError?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &trouble) { try? FileManager.default.copyItem(at: $0, to: to) }
        if let trouble { throw trouble }
        return to
    }

    private func begin(_ profile: String) async throws {
        site = try await Site(main: "<meta name=viewport content='width=device-width'><title>Small Page</title><body style='font:20px system-ui;padding:60px 20px'><h1>Small Page</h1>")
        more["VALERIE_ADD_EXTENSION"] = try zip().path
        try launch(profile, synced: false, open: [site.address + "/"])
        wait(app.navigationBars["Add Extension?"], 40)
        settle(1)
    }

    private func tools() {
        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1'")).firstMatch.tap()
        wait(app.textFields["address"])
        app.buttons["Tools"].tap()
        wait(app.navigationBars["Page Tools"])
        settle(1)
    }

    func testAddingOneChangesThePage() async throws {
        try await begin("extension")
        check(app.staticTexts["Read and change pages on 127.0.0.1"].exists, "it doesn’t say which pages")
        check(!words["Changed by Tiny Test"].exists, "it ran before anybody agreed")
        shot("extension-question")
        app.buttons["extension-yes"].tap()
        wait(app.navigationBars["Extensions"])
        settle(1)
        shot("extension-list")
        app.buttons["Done"].firstMatch.tap()
        until("its script didn’t change the page", 20) { self.words["Changed by Tiny Test"].exists }
        until("its worker didn’t answer") { self.words["Worker says hello tab known"].exists }
        shot("extension-page")

        // Still there after the app was closed.
        app.terminate()
        more = [:]
        try launch("extension", fresh: false, synced: false)
        until("it’s gone after a new start", 40) { self.words["Changed by Tiny Test"].exists }

        tools()
        app.buttons["Extensions"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Tiny Test' AND label CONTAINS '1.0'")).firstMatch
        wait(row)
        row.tap()
        wait(app.switches["On"])
        settle()
        shot("extension-detail")
        app.switches["On"].switches.firstMatch.tap()
        settle(1)
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Done"].firstMatch.tap()
        settle(1)
        // The bar that's away has one too, which is nowhere.
        until("no way to load it again") { self.app.buttons.matching(identifier: "Reload").allElementsBoundByIndex.contains { $0.isHittable } }
        app.buttons.matching(identifier: "Reload").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        until("the page didn’t load again without it", 20) { self.words["Small Page"].exists && !self.words["Changed by Tiny Test"].exists }
    }

    func testItsPopupOpens() async throws {
        try await begin("extension-popup")
        app.buttons["extension-yes"].tap()
        wait(app.navigationBars["Extensions"])
        settle(1)
        app.buttons["Done"].firstMatch.tap()
        until("the page didn’t open", 20) { self.words["Changed by Tiny Test"].exists }
        tools()
        app.buttons["Extensions"].tap()
        let button = app.buttons["extension-button"]
        wait(button)
        settle(1)
        shot("extension-buttons")
        button.tap()
        until("its popup didn’t open", 20) { self.words["Tiny popup"].exists }
        until("it doesn’t know the tab") { self.words["You are on Small Page"].exists }
        settle(1)
        shot("extension-popup")
    }
}
import XCTest

/// Web extensions: adding one, what it does to a page, its popup, and switching it off.
@MainActor final class ExtensionTests: Walk {
    private var site: Site!
    private var words: XCUIElementQuery { app.webViews.staticTexts }

    /// A small extension as a .zip file: a script for pages, a worker that answers it, and a popup that asks for the tab.
    private func zip() throws -> URL {
        let files = [
            "manifest.json": #"""
            {"manifest_version": 3, "name": "Tiny Test", "version": "1.0", "description": "Adds a line to the page.",
             "permissions": ["storage", "tabs"], "content_scripts": [{"matches": ["http://127.0.0.1/*"], "js": ["content.js"], "run_at": "document_end"}],
             "background": {"service_worker": "worker.js"}, "action": {"default_title": "Look at the tab", "default_popup": "popup.html"}}
            """#,
            "content.js": """
            const line = t => { const p = document.createElement('p'); p.textContent = t; document.body.append(p); };
            line('Changed by Tiny Test');
            chrome.runtime.sendMessage('hello').then(r => line('Worker says ' + r), e => line('Worker failed: ' + e));
            """,
            "worker.js": "chrome.runtime.onMessage.addListener((m, from, answer) => { answer(m + ' tab ' + (from.tab ? 'known' : 'missing')); });",
            "popup.html": "<!doctype html><meta name=viewport content='width=device-width'><body style='width:300px;font:20px system-ui'><p>Tiny popup</p><script src=popup.js></script>",
            "popup.js": """
            chrome.tabs.query({ active: true, currentWindow: true }).then(t => {
              const p = document.createElement('p'); p.textContent = 'You are on ' + (t[0] ? t[0].title : 'nothing'); document.body.append(p);
            });
            """,
        ]
        let folder = FileManager.default.temporaryDirectory.appending(path: "tiny-\(UUID().uuidString)/tiny-test"), to = folder.deletingLastPathComponent().appending(path: "tiny.zip")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in files { try Data(text.utf8).write(to: folder.appending(path: name)) }
        var trouble: NSError?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &trouble) { try? FileManager.default.copyItem(at: $0, to: to) }
        if let trouble { throw trouble }
        return to
    }

    private func begin(_ profile: String) async throws {
        site = try await Site(main: "<meta name=viewport content='width=device-width'><title>Small Page</title><body style='font:20px system-ui;padding:60px 20px'><h1>Small Page</h1>")
        more["VALERIE_ADD_EXTENSION"] = try zip().path
        try launch(profile, synced: false, open: [site.address + "/"])
        wait(app.navigationBars["Add Extension?"], 40)
        settle(1)
    }

    private func tools() {
        app.buttons.matching(NSPredicate(format: "label CONTAINS '127.0.0.1'")).firstMatch.tap()
        wait(app.textFields["address"])
        app.buttons["Tools"].tap()
        wait(app.navigationBars["Page Tools"])
        settle(1)
    }

    func testAddingOneChangesThePage() async throws {
        try await begin("extension")
        check(app.staticTexts["Read and change pages on 127.0.0.1"].exists, "it doesn’t say which pages")
        check(!words["Changed by Tiny Test"].exists, "it ran before anybody agreed")
        shot("extension-question")
        app.buttons["extension-yes"].tap()
        wait(app.navigationBars["Extensions"])
        settle(1)
        shot("extension-list")
        app.buttons["Done"].firstMatch.tap()
        until("its script didn’t change the page", 20) { self.words["Changed by Tiny Test"].exists }
        until("its worker didn’t answer") { self.words["Worker says hello tab known"].exists }
        shot("extension-page")

        // Still there after the app was closed.
        app.terminate()
        more = [:]
        try launch("extension", fresh: false, synced: false)
        until("it’s gone after a new start", 40) { self.words["Changed by Tiny Test"].exists }

        tools()
        app.buttons["Extensions"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Tiny Test' AND label CONTAINS '1.0'")).firstMatch
        wait(row)
        row.tap()
        wait(app.switches["On"])
        settle()
        shot("extension-detail")
        app.switches["On"].switches.firstMatch.tap()
        settle(1)
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Done"].firstMatch.tap()
        settle(1)
        // The bar that's away has one too, which is nowhere.
        until("no way to load it again") { self.app.buttons.matching(identifier: "Reload").allElementsBoundByIndex.contains { $0.isHittable } }
        app.buttons.matching(identifier: "Reload").allElementsBoundByIndex.first { $0.isHittable }?.tap()
        until("the page didn’t load again without it", 20) { self.words["Small Page"].exists && !self.words["Changed by Tiny Test"].exists }
    }

    func testItsPopupOpens() async throws {
        try await begin("extension-popup")
        app.buttons["extension-yes"].tap()
        wait(app.navigationBars["Extensions"])
        settle(1)
        app.buttons["Done"].firstMatch.tap()
        until("the page didn’t open", 20) { self.words["Changed by Tiny Test"].exists }
        tools()
        app.buttons["Extensions"].tap()
        let button = app.buttons["extension-button"]
        wait(button)
        settle(1)
        shot("extension-buttons")
        button.tap()
        until("its popup didn’t open", 20) { self.words["Tiny popup"].exists }
        until("it doesn’t know the tab") { self.words["You are on Small Page"].exists }
        settle(1)
        shot("extension-popup")
    }
}
