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
    /// The tabs that agents work on at your computers.
    private(set) var jobs: [AgentWork.Job] = []
    /// The request you answered last: what comes of it stays above the bar until it's over or you put it away.
    private(set) var helped: (ask: AgentAsk, at: ContinuousClock.Instant)?
    /// The one you watch.
    private(set) var watched: AgentWork.Job?
    private(set) var picture: (shown: AgentPicture, image: UIImage)?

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
    /// Whether its page is the one on screen: then the request is one line above the bar.
    func isOnPage(_ a: AgentAsk) -> Bool { tabs[a.id] != nil && tabs[a.id] == browser.activeTab }
    /// What the agent does that you just helped. The computer takes a moment to say so itself.
    var goesOn: AgentWork.Job? {
        guard let h = helped, browser.config.mobile.agentsAtWork else { return nil }
        return AgentWork.job(after: h.ask, in: jobs) ?? (.now - h.at < .seconds(45) ? AgentWork.Job(h.ask) : nil)
    }
    /// The start page of the Mobile space lists every job, so there the one above the bar would be a second one.
    var showsGoesOn: Bool { goesOn != nil && !(browser.activeTab == nil && browser.space.kind == .mobile) }
    /// Something of an agent stands above the bar.
    var isOverBar: Bool { current.map(isOnPage) ?? false || showsGoesOn }
    /// For the start page: the one you just helped too, before its computer has said so.
    var shownJobs: [AgentWork.Job] {
        guard browser.config.mobile.agentsAtWork else { return [] }
        return jobs + [goesOn].compactMap(\.self).filter { $0.tab == nil }
    }
    private var plain: Bool {
        #if DEBUG
        folder != nil
        #else
        false
        #endif
    }
    /// Whether to ask while setting up. Without sync no agent can reach you, so asking would be for nothing.
    var asksAtSetup: Bool { isOn && browser.config.mobile.askNotifications && notifies == .notDetermined }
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
        let wait = helped != nil && goesOn?.tab == nil ? 4.0 : asks.isEmpty && jobs.isEmpty ? 60 : 10
        again = Task {
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled, UIApplication.shared.applicationState != .background { look() }
        }
    }

    private func read(_ post: any AgentPost) async {
        let pile: AgentPile
        do { pile = try await post.look() } catch { return Log.line("agents", "couldn't look for requests: \(error)") }
        let sealed = pile.asks
        let work = browser.config.mobile.agentsAtWork ? AgentWork.jobs(pile.work.compactMap { id, d in open(d).flatMap { try? JSONDecoder().decode(AgentWork.self, from: $0) }.flatMap { $0.id == id ? $0 : nil } }) : []
        if work != jobs { withAnimation(Motion.move) { jobs = work } }
        if helped != nil, goesOn == nil { withAnimation(Motion.move) { helped = nil } }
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
        browser.page(id).reloadIfBlank()
    }

    // MARK: what goes on

    /// Puts away the line above the bar; the start page still has it.
    func putAwayHelped() { withAnimation(Motion.move) { helped = nil } }

    func watch(_ j: AgentWork.Job) {
        (watched, picture) = (j, nil)
        browser.sheet = .watching
    }

    /// Pictures of the tab, for as long as its sheet is there.
    func keepWatching() async {
        guard let post, let first = watched else { return }
        var asked: ContinuousClock.Instant?, name: String?
        while !Task.isCancelled {
            // You may have opened it before the computer said which tab it is.
            if let now = jobs.first(where: { $0.id == first.id }) ?? (first.tab == nil ? goesOn : nil), now != watched { watched = now }
            if let j = watched, let tab = j.tab {
                if asked.map({ .now - $0 > .seconds(12) }) ?? true,
                   let words = try? JSONEncoder().encode(AgentWatch(id: j.computer, tab: tab, until: BrowserState.now() + 40)), let sealed = seal(words) {
                    name = "watch-" + j.computer
                    do { try await post.put("watch-" + j.computer, sealed) } catch { Log.line("agents", "couldn't ask for pictures: \(error)") }
                    asked = .now
                }
                if let d = await post.get("picture-" + j.computer).flatMap(open), let p = try? JSONDecoder().decode(AgentPicture.self, from: d),
                   p.id == j.computer, p.tab == tab, p.at > (picture?.shown.at ?? BrowserState.now() - 30), let image = UIImage(data: p.jpeg) {
                    withAnimation(Motion.fade) { picture = (p, image) }
                }
            }
            try? await Task.sleep(for: .seconds(2))
        }
        // This task is over already, and the network would refuse it.
        if let name { Task { await post.remove(name) } }
    }

    /// Whether the agent still is on the tab you watch.
    var stillWorks: Bool { watched.map { w in w.tab == nil ? goesOn != nil : jobs.contains { $0.id == w.id } } ?? false }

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
            if done, browser.config.mobile.agentsAtWork, a.site != nil || !a.choices.isEmpty {
                withAnimation(Motion.move) { helped = (a, .now) }
                UIAccessibility.post(notification: .announcement, argument: String(localized: "Sent. \(a.who) goes on."))
                lookAgain()
            } else { browser.say(a.from.isEmpty ? String(localized: "Sent to your computer") : String(localized: "Sent to \(a.from)")) }
            // You've just seen what it's good for, and iOS asks this once.
            if notifies == .notDetermined, !plain { await askToNotify() }
        }
    }

    // MARK: notifications

    func readNotifies() async {
        await readStatus()
        await subscribe()
    }

    private func readStatus() async { notifies = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus }

    func askToNotify() async {
        do { _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) } catch {
            Log.line("agents", "couldn't ask to send notifications: \(error)")
        }
        await readStatus()
        // Not waited for: it needs iCloud, and you go on meanwhile.
        Task { await subscribe() }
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
        (jobs, helped, watched, picture) = ([], nil, nil, nil)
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
