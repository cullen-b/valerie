#if canImport(UIKit)
import Observation
import SwiftUI
import UserNotifications
import ValerieCore
import WebKit

/// Requests of agents on your computer that wait for you: sign in or pick here, and the agent there goes on.
@Observable final class AgentDesk: NSObject {
    private(set) var asks: [AgentAsk] = []
    /// The tab each one's page is open in. Only from there does a sign-in go to the computer.
    private(set) var tabs: [String: TabID] = [:]
    /// Put away for now; they're back when you come back to the app.
    private(set) var hidden: Set<String> = []
    private(set) var sending = false
    private(set) var notifies: UNAuthorizationStatus?

    @ObservationIgnored private unowned let browser: Browser
    @ObservationIgnored private var post: (any AgentPost)?
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var again: Task<Void, Never>?
    @ObservationIgnored private var subscribed = false
    /// Answered here, though iCloud may still list them for a moment.
    @ObservationIgnored private var answered: Set<String> = []
    #if DEBUG
    /// Test runs read and write plain JSON in a folder.
    @ObservationIgnored private let folder = ProcessInfo.processInfo.environment["VALERIE_AGENT_FOLDER"].map { URL(filePath: $0) }
    #endif

    init(_ browser: Browser) {
        self.browser = browser
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    var current: AgentAsk? { asks.first { !hidden.contains($0.id) } }
    private var plain: Bool {
        #if DEBUG
        folder != nil
        #else
        false
        #endif
    }
    /// It takes the sync key, so that only your own devices can ask and read.
    var isOn: Bool { plain || browser.sync.key != nil }

    private func way() -> (any AgentPost)? {
        #if DEBUG
        if let folder { return FolderAgentPost(folder: folder) }
        #endif
        #if targetEnvironment(simulator)
        return nil // A simulator has no iCloud account.
        #else
        return CloudAgentPost()
        #endif
    }

    /// You came to the app, or a notification did.
    func cameBack() {
        hidden = []
        look()
        Task { await readNotifies() }
    }

    func look() {
        guard isOn, looking == nil else { return }
        if post == nil { post = way() }
        guard let post else { return }
        looking = Task {
            await read(post)
            looking = nil
            lookAgain()
        }
    }

    /// While one shows, it may be answered at the computer any moment. Otherwise a new one may come that no notification tells of.
    private func lookAgain() {
        again?.cancel()
        guard UIApplication.shared.applicationState != .background else { return }
        let wait = asks.isEmpty ? 60.0 : 10
        again = Task {
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled, UIApplication.shared.applicationState != .background { look() }
        }
    }

    private func read(_ post: any AgentPost) async {
        let sealed: [String: Data]
        do { sealed = try await post.asks() } catch { return Log.line("agents", "couldn't look for requests: \(error)") }
        var found: [AgentAsk] = []
        for (id, data) in sealed where !answered.contains(id) {
            guard let words = open(data), let a = try? JSONDecoder().decode(AgentAsk.self, from: words), a.id == id else {
                Log.line("agents", "a request that this device can't read")
                continue
            }
            if a.isOver { await post.drop(id) } else { found.append(a) }
        }
        found.sort { ($0.at, $0.id) < ($1.at, $1.id) }
        answered.formIntersection(sealed.keys)
        let gone = asks.filter { a in !found.contains { $0.id == a.id } }
        if found != asks { withAnimation(Motion.move) { asks = found } }
        for a in gone { forget(a.id) }
    }

    private func open(_ data: Data) -> Data? { plain ? data : browser.sync.key.flatMap { try? Data(Crypt.open($0, data)) } }
    private func seal(_ data: Data) -> Data? { plain ? data : browser.sync.key.flatMap { try? Data(Crypt.seal($0, data)) } }

    private func forget(_ id: String) {
        tabs[id] = nil
        hidden.remove(id)
        if asks.isEmpty { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }
    }

    func hide(_ a: AgentAsk) { withAnimation(Motion.move) { _ = hidden.insert(a.id) } }

    /// Opens its page in a space with the same sign-ins as the computer's tab.
    func openPage(_ a: AgentAsk) {
        guard ["http", "https"].contains(URL(string: a.url)?.scheme?.lowercased()) else { return }
        browser.drawerOpen = false
        browser.commandBar = nil
        if let t = tabs[a.id], browser.state.tabs[t] != nil { return browser.go(to: t) }
        let spaces = browser.state.spaces, here = browser.state.activeSpace
        func fits(_ i: Int) -> Bool { spaces[i].kind != .private && browser.profile(of: spaces[i]) == a.profile }
        let space = fits(here) ? here : spaces.indices.first(where: fits) ?? spaces.indices.first { spaces[$0].kind == .shared } ?? here
        if space != here { browser.go(toSpace: space) }
        let id = browser.open(a.url, title: a.title, in: space)
        withAnimation(Motion.move) { tabs[a.id] = id }
    }

    /// Whether answering now takes the site's sign-in along.
    func sendsSignIn(_ a: AgentAsk) -> Bool { a.choices.isEmpty && a.site != nil && tabs[a.id].map { browser.state.tabs[$0] != nil } == true }

    func answer(_ a: AgentAsk, done: Bool, choice: String? = nil) {
        guard !sending, let post else { return }
        sending = true
        Task {
            defer { sending = false }
            var out = AgentAnswer(to: a, done: done, choice: choice, from: browser.sync.deviceName)
            let tab = tabs[a.id]
            if done, sendsSignIn(a), let site = a.site, let tab {
                let page = browser.page(tab)
                out.url = browser.state.tabs[tab]?.url ?? ""
                out.cookies = await page.web.configuration.websiteDataStore.httpCookieStore.allCookies().map(AgentAnswer.Cookie.init).filter { $0.belongs(to: site) }
            }
            guard let words = try? JSONEncoder().encode(out), let sealed = seal(words) else { return browser.say("Couldn’t send it. Try again.") }
            do { try await post.answer(a.id, sealed) } catch {
                Log.line("agents", "couldn't send an answer: \(error)")
                browser.feel(.failed)
                return browser.say("Couldn’t send it. Check your connection and try again.")
            }
            answered.insert(a.id)
            withAnimation(Motion.move) { asks.removeAll { $0.id == a.id } }
            forget(a.id)
            if let tab, browser.state.tabs[tab] != nil { browser.close(tab, quietly: true) }
            browser.feel(.done)
            browser.say(a.from.isEmpty ? String(localized: "Sent to your computer") : String(localized: "Sent to \(a.from)"))
            // You've just seen what it's good for, and iOS asks this once.
            if notifies == .notDetermined, !plain { await askToNotify() }
        }
    }

    // MARK: notifications

    func readNotifies() async {
        notifies = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        await subscribe()
    }

    func askToNotify() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        await readNotifies()
    }

    /// On each start, so that it's there again after the app moved to a new device.
    private func subscribe() async {
        guard notifies == .authorized, isOn, !subscribed, !plain, let post = post ?? way() else { return }
        subscribed = true
        UIApplication.shared.registerForRemoteNotifications()
        do { try await post.subscribe() } catch {
            subscribed = false
            Log.line("agents", "couldn't turn on notifications for agents' requests: \(error)")
        }
    }

    /// Without sync nothing here can be read, so nothing should call you either.
    func stop() {
        (asks, tabs, hidden, subscribed) = ([], [:], [], false)
        again?.cancel()
        if !plain { UIApplication.shared.unregisterForRemoteNotifications() }
    }
}

extension AgentDesk: UNUserNotificationCenterDelegate {
    /// With the app open the card itself says it.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await cameBack()
        return []
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await tapped()
    }

    private func tapped() {
        browser.sheet = nil
        cameBack()
    }
}
#endif
