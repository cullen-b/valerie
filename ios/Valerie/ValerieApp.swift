import BackgroundTasks
import SwiftUI
import ValerieUI

@main
struct ValerieApp: App {
    private static let refresh = "dev.valerie.browser.sync"
    @Environment(\.scenePhase) private var phase
    @State private var browser = Self.makeBrowser()

    var body: some Scene {
        WindowGroup { RootView(browser) }
            .commands { ValerieCommands(browser) }
            .onChange(of: phase) { _, now in
                if now == .background { leave() }
            }
            .backgroundTask(.appRefresh(Self.refresh)) {
                await Self.plan()
                await browser.syncInBackground()
            }
    }

    private static func makeBrowser() -> Browser {
        var folder = URL.applicationSupportDirectory.appending(path: "Valerie")
        var sync: URL?
        #if DEBUG
        // Test runs keep their own data and can sync through a plain folder.
        let env = ProcessInfo.processInfo.environment
        if let name = env["VALERIE_PROFILE"] { folder = URL.applicationSupportDirectory.appending(path: "Test-" + name) }
        if env["VALERIE_FRESH"] != nil { try? FileManager.default.removeItem(at: folder) }
        sync = env["VALERIE_SYNC_FOLDER"].map { URL(filePath: $0) }
        #endif
        let browser = Browser(folder: folder, syncFolder: sync, githubClientID: Bundle.main.object(forInfoDictionaryKey: "ValerieGitHubClientID") as? String ?? "")
        #if DEBUG
        if env["VALERIE_WELCOMED"] != nil { browser.skipWelcome() }
        browser.openForTests(env["VALERIE_OPEN"]?.components(separatedBy: " ") ?? [])
        #endif
        return browser
    }

    /// Saves pages and sends a last sync while the system still lets the app run.
    private func leave() {
        Self.plan()
        let app = UIApplication.shared
        // The system calls back if time runs out before the work is done.
        let work = Task {
            await browser.willLeave()
            await browser.syncInBackground()
        }
        let time = app.beginBackgroundTask { work.cancel() }
        Task {
            await work.value
            app.endBackgroundTask(time)
        }
    }

    private static func plan() {
        let r = BGAppRefreshTaskRequest(identifier: refresh)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }
}
