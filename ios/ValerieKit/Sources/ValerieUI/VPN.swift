#if canImport(UIKit)
import Network
import Observation
import UIKit
import ValerieCore
import ValerieVPN
import WebKit

/// VPNs: Tailscale inside Valerie, for its own pages only, and shortcuts that switch the VPN of any other app.
@Observable final class VPN {
    enum Phase: Equatable {
        case off, connecting, on
        /// Tailscale has a page to sign in on.
        case signIn(String)
        /// Someone who runs the tailnet has to approve this device first.
        case approval
        case failed(String)
    }

    private(set) var device = VPNDevice() { didSet { if device != oldValue { browser?.store.save(device, "vpn.json", backedUp: false) } } }
    private(set) var phase = Phase.off
    private(set) var name = ""
    @ObservationIgnored private weak var browser: Browser?
    /// You disconnected it by hand: only you connect it again.
    @ObservationIgnored private var stoppedByHand = false
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var stopping: Task<Void, Never>?
    @ObservationIgnored private var switching: Task<Void, Never>?
    /// The shortcut that `switching` is about to run.
    @ObservationIgnored private var next: String?
    /// The button's shortcut is running.
    @ObservationIgnored private var turningOn = false
    @ObservationIgnored private var retrying: Task<Void, Never>?
    @ObservationIgnored private var seen: Set<String> = []
    @ObservationIgnored private var proxied: [String] = []
    @ObservationIgnored private var port: Int?
    @ObservationIgnored private var leftAt: Date?
    /// The tab with Tailscale's sign-in page.
    @ObservationIgnored private var signInTab: TabID?
    /// Only for this launch, so that nothing else on the device can use the proxy.
    @ObservationIgnored private let password = Crypt.hex(Crypt.random(16))
    @ObservationIgnored private let key = Crypt.hex(Crypt.random(16))
    /// The library is asked one thing at a time, and never on the main thread.
    private static let queue = DispatchQueue(label: "valerie.vpn", qos: .userInitiated)

    func begin(_ browser: Browser) {
        self.browser = browser
        device = browser.store.load(VPNDevice.self, "vpn.json") ?? VPNDevice()
        TailnetKeys.account.withLock { $0 = browser.store.folder.lastPathComponent }
    }

    private var config: VPNConfig { browser?.config.vpn() ?? VPNConfig() }
    var connect: VPNConfig.Connect {
        get { device.connect ?? config.connect }
        set {
            device.connect = newValue
            if newValue != .off { stoppedByHand = false }
            look()
        }
    }

    var when: VPNConfig.When {
        get { device.when ?? config.when }
        set {
            device.when = newValue
            look()
        }
    }

    // MARK: Tailscale

    private static func ask<T: Sendable>(_ what: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in queue.async { done.resume(returning: what()) } }
    }

    nonisolated private static func words(_ p: UnsafeMutablePointer<CChar>?) -> String? {
        guard let p else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    private static func state() async -> TailnetState {
        await ask { words(VPNState()).flatMap { try? JSONDecoder().decode(TailnetState.self, from: Data($0.utf8)) } ?? TailnetState() }
    }

    private var ownName: String {
        let n = config.name.isEmpty ? "valerie-\(UIDevice.current.model)" : config.name
        return String(n.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }.prefix(63))
    }

    /// Starts Tailscale unless it runs, and keeps `phase` up to date from then on.
    func start() {
        guard watching == nil else { return }
        (phase, stoppedByHand) = (.connecting, false)
        let folder = (browser?.store.folder ?? .temporaryDirectory).appending(path: "tailscale").path, name = ownName, control = config.controlURL
        watching = Task { [weak self] in
            let began = ContinuousClock.now
            let trouble = await Self.ask { Self.words(VPNStart(folder, name, control, TailnetKeys.read() ?? "", { TailnetKeys.save(String(cString: $0)) })) }
            guard !Task.isCancelled else { return }
            if let trouble {
                Log.line("vpn", "Tailscale didn't start: \(trouble)")
                self?.phase = .failed(trouble)
                self?.watching = nil
                return
            }
            while !Task.isCancelled {
                let s = await Self.state()
                guard !Task.isCancelled, let self else { return }
                let was = phase
                await take(s)
                if phase == .on, was != .on { Log.line("vpn", "Tailscale connected in \((ContinuousClock.now - began).milliseconds) ms") }
                // Often at first, then only for computers that join or leave.
                try? await Task.sleep(for: phase == .on ? .seconds(15) : ContinuousClock.now - began < .seconds(20) ? .milliseconds(100) : .seconds(1))
            }
        }
    }

    private func take(_ s: TailnetState) async {
        switch s.state {
        case "Running":
            name = s.name
            let places = TailnetPlaces(hosts: s.hosts.sorted(), domains: s.domains, routes: s.routes.sorted())
            if device.places != places { device.places = places }
            if port == nil { await openProxy() }
            guard port != nil else { return phase = .failed(String(localized: "The connection inside this device didn’t open.")) }
            useProxy()
            guard phase != .on else { return }
            phase = .on
            if !device.signedIn { signedIn() }
        case "NeedsLogin":
            if !s.login.isEmpty { phase = .signIn(s.login) }
        case "NeedsMachineAuth": phase = .approval
        default: if phase == .on { phase = .connecting }
        }
    }

    private func openProxy() async {
        let password = password
        let p = await Self.ask { Int(VPNProxy("valerie", password)) }
        port = p > 0 ? p : nil
        proxied = []
        if port == nil { Log.line("vpn", "the proxy didn't open") }
    }

    /// Sends the tailnet's addresses through it, and nothing else.
    private func useProxy() {
        guard let port, let end = NWEndpoint.Port(rawValue: UInt16(port)), let browser else { return }
        let hosts = device.places.proxied(sites: config.sites, seen: seen)
        guard hosts != proxied else { return }
        proxied = hosts
        var p = ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: end))
        p.applyCredential(username: "valerie", password: password)
        p.allowFailover = false
        p.matchDomains = hosts
        browser.engine.proxies = [p]
    }

    func stop(byHand: Bool = false) {
        if byHand { stoppedByHand = true }
        guard watching != nil || phase != .off else { return }
        watching?.cancel()
        stopping?.cancel()
        (watching, stopping, port, proxied, phase) = (nil, nil, nil, [], .off)
        browser?.engine.proxies = []
        Self.queue.async { VPNStop() }
    }

    /// Whether a page there waits for Tailscale. Before you've signed in on this device it never does: the Tailscale app may be on.
    func wants(_ url: URL) -> Bool {
        guard device.signedIn, connect != .off || phase == .on, !stoppedByHand, ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host() else { return false }
        return device.places.holds(host, sites: config.sites)
    }

    /// Connects if it has to. Nil: the page can load; otherwise why not.
    func ready(for url: URL) async -> PageProblem? {
        let host = TailnetPlaces.plain(url.host() ?? "")
        start()
        for _ in 0..<150 {
            switch phase {
            case .on:
                if seen.count < 500, !device.places.hosts.contains(host), Routing.isIPAddress(host) { seen.insert(host) }
                useProxy()
                return nil
            case .signIn:
                return PageProblem(title: String(localized: "Sign in to Tailscale again"), detail: String(localized: "This device’s sign-in has ended, so \(host) can’t be reached."), url: url.absoluteString, fix: .signIn)
            case .approval:
                return PageProblem(title: String(localized: "Waiting for approval"), detail: String(localized: "Someone who manages your tailnet has to approve this device. Then try again."), url: url.absoluteString)
            case .failed(let why): return PageProblem(title: String(localized: "Tailscale didn’t connect"), detail: why, url: url.absoluteString)
            case .off: return PageProblem(title: String(localized: "Tailscale is off"), detail: String(localized: "\(host) is on your tailnet."), url: url.absoluteString)
            case .connecting: try? await Task.sleep(for: .milliseconds(100))
            }
        }
        Log.line("vpn", "Tailscale took more than 15 seconds")
        return PageProblem(title: String(localized: "Tailscale is taking too long"), detail: String(localized: "Check your internet connection, then try again."), url: url.absoluteString)
    }

    /// A page of a tailnet didn't open and Tailscale isn't set up here: that can be why.
    func offers(for url: String) -> Bool {
        guard !device.signedIn, let host = URL(string: url)?.host() else { return false }
        return TailnetPlaces.isTailscale(TailnetPlaces.plain(host))
    }

    /// Opens Tailscale's sign-in page in a tab, once it has one.
    func signIn() {
        start()
        Task {
            for _ in 0..<200 {
                if case .signIn(let page) = phase {
                    browser?.sheet = nil
                    signInTab = browser?.open(page)
                    return
                }
                if phase == .on { return signedIn() }
                if case .failed = phase { return }
                try? await Task.sleep(for: .milliseconds(100))
            }
            stop()
            phase = .failed(String(localized: "Tailscale didn’t answer. Check your internet connection."))
        }
    }

    private func signedIn() {
        device.signedIn = true
        browser?.feel(.done)
        browser?.say(String(localized: "Tailscale is connected"))
        if let tab = signInTab, browser?.state.tabs[tab] != nil { browser?.close(tab, quietly: true) }
        signInTab = nil
        // What failed for want of it.
        if let p = browser?.activePage, let u = p.problem.flatMap({ URL(string: $0.url) }), wants(u) { p.reload() }
        look()
    }

    func signOut() async {
        if watching == nil { start() }
        for _ in 0..<50 where phase == .connecting { try? await Task.sleep(for: .milliseconds(100)) }
        if let trouble = await Self.ask({ Self.words(VPNLogout()) }) { Log.line("vpn", "signing out of Tailscale: \(trouble)") }
        stop()
        // After the library's last word, which could write them again.
        await Self.ask { TailnetKeys.save(nil) }
        (device.signedIn, device.places, seen, name) = (false, TailnetPlaces(), [], "")
        browser?.say(String(localized: "Signed out of Tailscale"))
    }

    // MARK: where you are

    /// After every move between pages and spaces, and when the app comes back.
    func look() {
        lookAtTailnet()
        lookAtShortcuts()
    }

    private func lookAtTailnet() {
        guard let browser, device.signedIn else { return }
        if connect == .open, !stoppedByHand { start() }
        let shown = browser.visible.contains { id in browser.state.tabs[id].flatMap { URL(string: $0.url) }.map(wants) ?? false }
        if shown || connect == .open {
            stopping?.cancel()
            stopping = nil
        } else if phase == .on, stopping == nil, connect == .links, config.stayMinutes > 0 {
            let minutes = config.stayMinutes
            stopping = Task { [weak self] in
                try? await Task.sleep(for: .seconds(minutes * 60))
                if !Task.isCancelled { self?.stop() }
            }
        }
    }

    func left() { leftAt = .now }

    /// iOS stops the app a few seconds after you leave it, and closes its sockets: the proxy's, and Tailscale's own.
    func cameBack() {
        let away = leftAt.map { Date.now.timeIntervalSince($0) } ?? 0
        leftAt = nil
        if phase == .on, away > 0 {
            if away > 20 {
                let byHand = stoppedByHand
                stop()
                stoppedByHand = byHand
                start()
            } else {
                Task {
                    port = nil
                    await openProxy()
                    useProxy()
                }
            }
        }
        look()
    }

    // MARK: shortcuts

    func shortcuts(in space: String) -> VPNShortcuts { browser.map { device.shortcuts(in: space, $0.config) } ?? VPNShortcuts() }

    func setShortcuts(_ s: VPNShortcuts, in space: String) { device.shortcuts[space] = s }

    /// The space got another name here, or was removed.
    func renamed(_ space: String, to new: String?) {
        guard let s = device.shortcuts.removeValue(forKey: space), let new else { return }
        device.shortcuts[new] = s
    }

    var listsShortcuts: Bool { config.listsShortcuts }
    /// From your computers and from this device itself.
    var shortcutNames: [String] { VPNSwitch.list((browser?.devices ?? []).flatMap { $0.shortcuts ?? [] } + (device.names ?? [])) }
    /// Valerie's own shortcut was asked for the names and didn't answer.
    private(set) var noNames = false

    func askForNames() {
        noNames = false
        run(VPNSwitch.helper, listing: true)
    }

    private var wanted: (shortcuts: VPNShortcuts?, hasPage: Bool) {
        guard let browser, browser.space.kind != .private else { return (nil, false) }
        return (shortcuts(in: browser.space.name), browser.activeTab != nil)
    }

    /// Your choice on this device, or else the settings, where a space can have its own.
    private var whenHere: VPNConfig.When { device.when ?? browser.map { $0.config.vpn(in: $0.space.name).when } ?? .button }

    private func lookAtShortcuts() {
        let now = wanted, run = device.switched.next(for: now.shortcuts, hasPage: now.hasPage, when: whenHere)
        if run != nil, run == next { return }
        switching?.cancel()
        next = run
        guard let run else { return device.switched.did(for: now.shortcuts, hasPage: now.hasPage, when: whenHere) }
        // Not for a space you only swipe past.
        let wait = run == now.shortcuts?.on ? 0.6 : config.offAfter
        switching = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            next = nil
            // Where you are by now decides.
            let now = wanted
            guard UIApplication.shared.applicationState == .active, browser?.between == nil, device.switched.next(for: now.shortcuts, hasPage: now.hasPage, when: whenHere) == run else { return }
            device.switched.did(for: now.shortcuts, hasPage: now.hasPage, when: whenHere)
            self.run(run)
        }
    }

    /// This space has a shortcut that turns a VPN on. Whether that VPN is on already, iOS doesn't say.
    var canTurnOn: Bool { wanted.shortcuts?.on.isEmpty == false }

    /// The button on a page that didn't load.
    func turnOn() {
        guard canTurnOn, let s = wanted.shortcuts else { return }
        switching?.cancel()
        next = nil
        device.switched.turnedOn(s)
        turningOn = true
        run(s.on)
    }

    /// iOS shows the Shortcuts app while it runs, and then comes back here.
    func run(_ name: String, listing: Bool = false) {
        guard let url = VPNSwitch.address(running: name, key: key, listing: listing) else { return }
        Log.line("vpn", "running a shortcut")
        UIApplication.shared.open(url) { [weak self] ok in
            guard !ok, let self else { return }
            didNotTurnOn()
            browser?.say(String(localized: "The Shortcuts app isn’t on this device"))
        }
    }

    /// Nothing to turn off again when you leave the space.
    private func didNotTurnOn() {
        if turningOn { device.switched.turnedOn(nil) }
        turningOn = false
    }

    /// True when the address is a shortcut's way back.
    func takes(_ url: URL) -> Bool {
        guard url.scheme == "valerie-app" else { return false }
        if let names = VPNSwitch.names(url, key: key) {
            noNames = names.isEmpty
            if !names.isEmpty { device.names = names }
            Log.line("vpn", "the shortcut that lists shortcuts sent \(names.count)")
            return true
        }
        guard let went = VPNSwitch.result(url, key: key) else { return true }
        guard went else {
            Log.line("vpn", "a shortcut didn't finish")
            didNotTurnOn()
            browser?.say(String(localized: "The VPN shortcut didn’t finish. Check its name in Settings, VPN."))
            return true
        }
        turningOn = false
        // The VPN needs a moment after its shortcut has ended.
        retrying?.cancel()
        retrying = Task { [weak self] in
            for _ in 0..<4 {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled, let browser = self?.browser else { return }
                for p in browser.visible.map(browser.page) where p.problem != nil { p.reload() }
            }
        }
        return true
    }
}

/// Tailscale's keys for this device, which never leave it.
nonisolated enum TailnetKeys {
    private static let service = "Valerie Tailscale"
    /// Test runs have their own.
    static let account = Mutex("Valerie")

    static func read() -> String? { Keychain().get(service, account.withLock { $0 }) }
    static func save(_ state: String?) { Keychain().set(service, account.withLock { $0 }, state, synced: false) }

    final class Mutex: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String
        init(_ value: String) { self.value = value }
        func withLock<T>(_ use: (inout String) -> T) -> T { lock.withLock { use(&value) } }
    }
}
#endif
