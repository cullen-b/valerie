import BackgroundTasks
import Security
import SwiftUI
import ValerieCore
import ValerieUI

@main
struct ValerieApp: App {
    private static let refresh = "dev.valerie.browser.sync"
    @Environment(\.scenePhase) private var phase
    @State private var browser = Self.makeBrowser()

    var body: some Scene {
        WindowGroup { AnyWindow(browser) }
            .commands { ValerieCommands(browser) }
            .onChange(of: phase) { _, now in
                if now == .background { leave() }
            }
            .backgroundTask(.appRefresh(Self.refresh)) {
                await Self.plan()
                await browser.syncInBackground()
            }
        // An iPad's windows with one page each.
        WindowGroup(for: WindowPage.self) { $page in if let page { AnyWindow(browser, opens: page) } }
    }

    private static func makeBrowser() -> Browser {
        var folder = URL.applicationSupportDirectory.appending(path: "Valerie")
        var sync: URL?
        #if DEBUG
        // Test runs keep their own data and can sync through a plain folder.
        let env = ProcessInfo.processInfo.environment
        if let name = env["VALERIE_PROFILE"] { folder = URL.applicationSupportDirectory.appending(path: "Test-" + name) }
        if env["VALERIE_FRESH"] != nil {
            try? FileManager.default.removeItem(at: folder)
            #if targetEnvironment(simulator)
            // The Keychain outlives the app. Never on a real device: this would delete the key from iCloud Keychain too.
            SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: Crypt.keyService, kSecUseDataProtectionKeychain: true,
                           kSecAttrSynchronizable: kSecAttrSynchronizableAny] as [CFString: Any] as CFDictionary)
            #endif
        }
        if let yaml = env["VALERIE_SETTINGS"] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Data(yaml.utf8).write(to: folder.appending(path: "config.yaml"))
        }
        sync = env["VALERIE_SYNC_FOLDER"].map { URL(filePath: $0) }
        #endif
        let browser = Browser(folder: folder, syncFolder: sync, githubClientID: Bundle.main.object(forInfoDictionaryKey: "ValerieGitHubClientID") as? String ?? "")
        Actions.begin(browser)
        #if DEBUG
        if env["VALERIE_WELCOMED"] != nil { browser.skipWelcome() }
        if let f = env["VALERIE_DOWNLOADS"] { browser.saveDownloads(to: URL(filePath: f)) }
        if let s = env["VALERIE_UNDO_STAYS"].flatMap(Double.init) { browser.undoStays = s }
        if let f = env["VALERIE_ADD_EXTENSION"] { browser.addExtension(from: URL(filePath: f)) }
        browser.openForTests(env["VALERIE_OPEN"]?.components(separatedBy: " ") ?? [], in: env["VALERIE_SPACE"])
        #endif
        return browser
    }

    /// Saves pages and sends a last sync while the system still lets the app run.
    private func leave() {
        Self.plan()
        // Siri learns the names of your spaces, now that nobody waits for the app.
        ValerieShortcuts.updateAppShortcutParameters()
        let time = ExtraTime()
        time.id = UIApplication.shared.beginBackgroundTask {
            // Time is up: what's here is saved, and the sync goes on when you're back.
            browser.saveEverything()
            time.end()
        }
        Task {
            await browser.willLeave()
            await browser.syncInBackground()
            await browser.finishDownloads()
            time.end()
        }
    }

    /// One for each time you leave the app: the system stops an app that doesn't give every one of them back.
    @MainActor private final class ExtraTime {
        var id = UIBackgroundTaskIdentifier.invalid

        func end() {
            if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
            id = .invalid
        }
    }

    private static func plan() {
        let r = BGAppRefreshTaskRequest(identifier: refresh)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }
}
