#if canImport(UIKit)
import SwiftUI
import ValerieCore
import WebKit

/// What you're asked before an extension is added.
struct ExtensionQuestion: Identifiable, Equatable {
    var id: String { new.place }
    var new: InstalledExtension
    var limits: [String]
    /// The version you have, when this is another one of it.
    var old: InstalledExtension?
}

/// An extension's button for the page that's open.
struct ExtensionButton: Identifiable {
    var id: String
    var title: String
    var label: String
    var icon: UIImage?
    var badge: String
    var enabled: Bool
}

/// The web extensions on this device, which WebKit runs from iOS 18.4 on. Before that, and while the setting is off, nothing here does
/// anything. The parts that need the newer system are in `ExtensionHost`, held as plain objects so that the app opens on older ones.
@Observable final class ExtensionDesk {
    private(set) var list: [InstalledExtension] = []
    var asking: ExtensionQuestion?
    private(set) var offers: [ExtensionOffer] = []
    /// Why the marketplace shows nothing; nil while it's being read or when it was.
    private(set) var offersTrouble: String?
    private(set) var offersRead = false
    /// What went wrong with the last one you tried to add.
    var trouble: String?
    /// The marketplace name of the one that's on its way, or "file".
    private(set) var adding: String?
    /// Goes up when a button, its badge or what runs has changed.
    fileprivate(set) var turn = 0

    @ObservationIgnored fileprivate weak var browser: Browser?
    /// By profile; private tabs have their own under "".
    @ObservationIgnored private var hosts: [String: AnyObject] = [:]
    @ObservationIgnored private var telling = false
    /// What an extension asked for and didn't get, until Valerie closes: it isn't asked for over and over.
    @ObservationIgnored private var refused: [String: Int] = [:]
    @ObservationIgnored private var lastAnswer: Task<Bool, Never>?

    init(_ browser: Browser) { self.browser = browser }

    static var hasEngine: Bool { if #available(iOS 18.4, *) { true } else { false } }
    var works: Bool { Self.hasEngine && browser?.config.mobile.extensions == true }
    var anyOn: Bool { works && list.contains(where: \.on) }

    private var folder: URL? { browser?.store.folder.appending(path: "extensions") }
    fileprivate func files(of e: InstalledExtension) -> URL? { folder?.appending(path: e.place) }

    // MARK: what's here

    func load() {
        guard let browser else { return }
        list = browser.store.load([InstalledExtension].self, "extensions.json") ?? []
        // What an app that was stopped in the middle left behind, but only once the list is known.
        guard !browser.store.waitsForUnlock, let folder else { return }
        let kept = Set(list.map(\.place))
        Task.detached(priority: .utility) {
            for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where !kept.contains(f.lastPathComponent) { try? FileManager.default.removeItem(at: f) }
        }
    }

    private func keep(_ change: (inout [InstalledExtension]) -> Void) {
        change(&list)
        browser?.store.save(list, "extensions.json")
        refresh()
    }

    func set(_ id: String, on: Bool) { keep { l in if let i = l.firstIndex(where: { $0.id == id }) { l[i].on = on } } }
    func set(_ id: String, inPrivate: Bool) { keep { l in if let i = l.firstIndex(where: { $0.id == id }) { l[i].inPrivate = inPrivate } } }

    func remove(_ id: String) {
        guard let e = list.first(where: { $0.id == id }) else { return }
        keep { $0.removeAll { $0.id == id } }
        if #available(iOS 18.4, *) { erase(id) }
        if let f = files(of: e) { try? FileManager.default.removeItem(at: f) }
        browser?.feel(.snap)
        browser?.say("\(e.title) removed")
    }

    /// What it saved goes with it, in every profile, also when it was off or a profile wasn't used since the start.
    @available(iOS 18.4, *) private func erase(_ id: String) {
        guard let browser else { return }
        let types = WKWebExtensionController.allExtensionDataTypes
        for p in browser.state.spaces.filter({ $0.kind != .private }).map(browser.profile).once {
            let c = (hosts[p] as? ExtensionHost)?.controller ?? ExtensionHost(self, profile: p, store: browser.engine.store(profile: p)).controller
            c.fetchDataRecords(ofTypes: types) { records in
                let his = records.filter { $0.uniqueIdentifier == id }
                if !his.isEmpty { c.removeData(ofTypes: types, from: his) {} }
            }
        }
    }

    // MARK: adding one

    /// Nothing runs before you've read what it can do and said yes.
    func add(file: URL) {
        add("file") {
            let opened = file.startAccessingSecurityScopedResource()
            defer { if opened { file.stopAccessingSecurityScopedResource() } }
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size <= ZipArchive.Limits().archive else { throw ExtensionProblem.tooBig }
            let data = try Data(contentsOf: file)
            return { try ZipArchive(data).unpackExtension(to: $0) }
        }
    }

    func add(_ offer: ExtensionOffer) {
        add(offer.name, offer: offer) {
            var files: [(String, Data)] = [], total = 0
            let limits = ZipArchive.Limits()
            for f in offer.files {
                let data = try f.checked(try await Self.fetch(f.url, atMost: limits.file))
                total += data.count
                guard total <= limits.total else { throw ExtensionProblem.tooBig }
                files.append((f.path, data))
            }
            let all = files
            return { folder in for (path, data) in all { try ExtensionFiles.write(data, path, in: folder) } }
        }
    }

    private func add(_ name: String, offer: ExtensionOffer? = nil, _ get: @escaping @concurrent @Sendable () async throws -> (@Sendable (URL) throws -> Void)) {
        guard works, adding == nil, let folder else { return }
        (adding, trouble) = (name, nil)
        Task {
            defer { adding = nil }
            let place = UUID().uuidString.lowercased(), to = folder.appending(path: place)
            do {
                let manifest = try await Task.detached {
                    let write = try await get()
                    try write(to)
                    return try ExtensionManifest.prepare(to)
                }.value
                let old = offer.flatMap { o in list.first { $0.market == o.name } }, stamp = offer?.stamp ?? ""
                let new = old?.updated(manifest, place: place, stamp: stamp) ?? InstalledExtension(manifest, place: place, market: offer?.name, stamp: stamp)
                asking = ExtensionQuestion(new: new, limits: manifest.limits, old: old)
            } catch {
                try? FileManager.default.removeItem(at: to)
                Log.line("extensions", "couldn't add \(name): \(error)")
                trouble = (error as? ExtensionProblem)?.errorDescription ?? error.localizedDescription
                browser?.feel(.failed)
            }
        }
    }

    func answer(_ q: ExtensionQuestion, yes: Bool) {
        guard asking == q else { return }
        asking = nil
        let drop = yes ? q.old : q.new
        if yes {
            keep { l in
                if let i = l.firstIndex(where: { $0.id == q.new.id }) { l[i] = q.new } else { l.append(q.new) }
            }
            browser?.feel(.done)
        }
        if let drop, let f = files(of: drop) { try? FileManager.default.removeItem(at: f) }
    }

    // MARK: the marketplace

    func readOffers() async {
        guard works, let index = browser?.config.marketplaceIndex, index.hasPrefix("https://") else { offersTrouble = "The marketplace is switched off."; return }
        do {
            offers = try ExtensionOffer.list(try await Self.fetch(index, atMost: 5 << 20))
            (offersRead, offersTrouble) = (true, nil)
        } catch {
            Log.line("extensions", "couldn't read the marketplace: \(error)")
            offersTrouble = ExtensionProblem.noList.errorDescription
        }
    }

    /// To a file first, so that a server which never stops sending can't fill the memory.
    @concurrent private nonisolated static func fetch(_ address: String, atMost most: Int) async throws -> Data {
        guard let url = URL(string: address), url.scheme == "https" else { throw ExtensionProblem.noList }
        let (file, response) = try await URLSession(configuration: .ephemeral).download(from: url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max <= most else { throw ExtensionProblem.tooBig }
        return try Data(contentsOf: file)
    }

    // MARK: running them

    /// What a page needs to have extensions, or nil: no extension is on for it, so that WebKit does nothing at all for them.
    func controller(profile: String?) -> AnyObject? {
        guard #available(iOS 18.4, *), let browser, works else { return nil }
        if let h = hosts[profile ?? ""] as? ExtensionHost { return h.controller }
        guard list.contains(where: { $0.on && (profile != nil || $0.inPrivate) }) else { return nil }
        let h = ExtensionHost(self, profile: profile, store: profile.map(browser.engine.store) ?? browser.engine.privateDataStore())
        hosts[profile ?? ""] = h
        h.apply(list)
        return h.controller
    }

    /// Brings what runs in line with the list and the setting. Pages made before the first extension are made again, where they were.
    func refresh() {
        guard #available(iOS 18.4, *), let browser else { return }
        if !works { hosts.values.compactMap { $0 as? ExtensionHost }.forEach { $0.apply([]) }; hosts = [:] }
        hosts.values.compactMap { $0 as? ExtensionHost }.forEach { $0.apply(list) }
        browser.remake { p in
            let hidden = browser.isPrivate(p.id), space = browser.state.place(of: p.id).map { browser.state.spaces[$0.space] } ?? browser.space
            return (p.web.configuration.webExtensionController == nil) != (self.controller(profile: hidden ? nil : browser.profile(of: space)) == nil)
        }
        turn += 1
    }

    /// Extensions are there before the page is, but never keep it waiting for long.
    func ready(for web: WKWebView) async {
        guard #available(iOS 18.4, *), let h = host(of: web) else { return }
        for _ in 0..<40 where h.starting { try? await Task.sleep(for: .milliseconds(50)) }
    }

    func forgetPrivate() { hosts[""] = nil }

    @available(iOS 18.4, *) private func host(of web: WKWebView) -> ExtensionHost? {
        guard let c = web.configuration.webExtensionController else { return nil }
        return hosts.values.compactMap { $0 as? ExtensionHost }.first { $0.controller === c }
    }

    /// Tabs changed. Several changes in one go are told as one.
    func tabsChanged() {
        guard !hosts.isEmpty, !telling else { return }
        telling = true
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            telling = false
            if #available(iOS 18.4, *) { hosts.values.compactMap { $0 as? ExtensionHost }.forEach { $0.sync() } }
        }
    }

    /// Their buttons for the page on screen.
    var buttons: [ExtensionButton] {
        _ = turn
        guard #available(iOS 18.4, *), let p = browser?.activePage, let h = host(of: p.web) else { return [] }
        return list.filter(\.on).compactMap { h.button($0, on: p.id) }
    }

    func press(_ id: String) {
        guard #available(iOS 18.4, *), let p = browser?.activePage, let h = host(of: p.web) else { return }
        h.press(id, on: p.id)
    }

    func openOptions(_ id: String) {
        guard #available(iOS 18.4, *) else { return }
        let running = hosts.sorted { $0.key > $1.key }.compactMap { $0.value as? ExtensionHost }
        if !running.contains(where: { $0.showOptions(id) }) { browser?.say("Open a web page first, then try again") }
    }

    func hasOptions(_ id: String) -> Bool {
        guard let e = list.first(where: { $0.id == id }), let f = files(of: e) else { return false }
        return (try? ExtensionManifest(folder: f))?.hasOptions == true
    }

    func limits(_ id: String) -> [String] {
        guard let e = list.first(where: { $0.id == id }), let f = files(of: e) else { return [] }
        return (try? ExtensionManifest(folder: f))?.limits ?? []
    }

    // MARK: asking for more

    /// Asks about one thing at a time. "Don't Allow" is what stands out, and after two of those it isn't asked again until Valerie closes.
    fileprivate func allows(_ e: InstalledExtension, permissions: [String] = [], hosts: [String] = []) async -> Bool {
        let wish = "\(e.id) \(permissions.sorted()) \(hosts.sorted())"
        let before = lastAnswer
        let answer = Task { [weak self] () -> Bool in
            _ = await before?.value
            guard let self, refused[wish, default: 0] < 2, list.contains(where: { $0.id == e.id && $0.on }) else { return false }
            let yes = await ask(e, ExtensionManifest.access(permissions: permissions, hosts: hosts))
            if yes {
                list.firstIndex { $0.id == e.id }.map { i in
                    list[i].given = (list[i].given + permissions).once
                    list[i].givenHosts = (list[i].givenHosts + hosts).once
                }
                browser?.store.save(list, "extensions.json")
            } else { refused[wish, default: 0] += 1 }
            return yes
        }
        lastAnswer = answer
        return await answer.value
    }

    private func ask(_ e: InstalledExtension, _ wants: [String]) async -> Bool {
        guard let top = Self.top else { return false }
        let a = UIAlertController(title: "Let \(e.title) do more?", message: "It asks to:\n" + wants.map { "• \($0)" }.joined(separator: "\n"), preferredStyle: .alert)
        var said: Bool?
        let no = UIAlertAction(title: "Don’t Allow", style: .cancel) { _ in said = false }
        a.addAction(no)
        a.addAction(UIAlertAction(title: "Allow", style: .default) { _ in said = true })
        a.preferredAction = no
        top.present(a, animated: true)
        // It can also go away unanswered, with the popup under it.
        var gone = 0
        while said == nil, gone < 5 {
            try? await Task.sleep(for: .milliseconds(100))
            gone = a.presentingViewController == nil ? gone + 1 : 0
        }
        return said == true
    }

    /// The controller that lies over everything else, where a question or a popup can go.
    fileprivate static var top: UIViewController? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.filter { $0.activationState == .foregroundActive }.flatMap(\.windows)
        guard var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController else { return nil }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

extension Browser {
    /// Adds a .zip file as if you had picked it: it asks first.
    public func addExtension(from file: URL) {
        sheet = .extensions
        extensions.add(file: file)
    }
}

// MARK: - iOS 18.4 and later

/// The extensions of one profile, with its cookies, or those of private tabs. Everything they see of Valerie is in this file: tabs with
/// their addresses and titles, and the pages themselves where they may.
@available(iOS 18.4, *)
final class ExtensionHost: NSObject {
    let controller: WKWebExtensionController
    fileprivate let profile: String?
    fileprivate weak var desk: ExtensionDesk?
    private var contexts: [String: WKWebExtensionContext] = [:]
    /// Which version of each runs or is about to.
    private var places: [String: String] = [:]
    private var opening = 0
    var starting: Bool { opening > 0 }

    private struct Seen: Equatable { var url: URL?, title: String?, loading: Bool, pinned: Bool }
    private lazy var window = ExtensionWindow(self)
    private var tabs: [TabID: ExtensionTab] = [:]
    private var seen: [TabID: Seen] = [:]
    private var order: [TabID] = []
    private var active: TabID?
    private var focused = false

    init(_ desk: ExtensionDesk, profile: String?, store: WKWebsiteDataStore) {
        (self.desk, self.profile) = (desk, profile)
        // Its own number for a profile, as the store has. What private ones keep goes with the last private tab.
        let c = profile.map { WKWebExtensionController.Configuration(identifier: Engine.id("valerie-extensions:\($0)")) } ?? .nonPersistent()
        let pages = WKWebViewConfiguration()
        pages.websiteDataStore = store
        pages.applicationNameForUserAgent = Engine.userAgentName
        c.webViewConfiguration = pages
        c.defaultWebsiteDataStore = store
        controller = WKWebExtensionController(configuration: c)
        super.init()
        controller.delegate = self
    }

    fileprivate var browser: Browser? { desk?.browser }

    // MARK: starting and stopping

    func apply(_ list: [InstalledExtension]) {
        let want = list.filter { $0.on && (profile != nil || $0.inPrivate) }
        for (id, place) in places where !want.contains(where: { $0.id == id && $0.place == place }) { stop(id) }
        for e in want where places[e.id] == nil {
            places[e.id] = e.place
            opening += 1
            Task {
                await start(e)
                opening -= 1
                desk?.turn += 1
            }
        }
    }

    private func stop(_ id: String) {
        places[id] = nil
        guard let c = contexts.removeValue(forKey: id) else { return }
        do { try controller.unload(c) } catch { Log.line("extensions", "couldn't stop one: \(error.localizedDescription)") }
    }

    private func start(_ e: InstalledExtension) async {
        guard let files = desk?.files(of: e) else { return }
        // By the names it has in Objective-C: the Swift ones need a library that iOS 18 and older don't have, and the app wouldn't open there.
        let (made, trouble) = await withCheckedContinuation { done in
            WKWebExtension.__extension(withResourceBaseURL: files) { x, error in done.resume(returning: (x, error)) }
        }
        guard places[e.id] == e.place else { return }
        guard let made else {
            Log.line("extensions", "\(e.title) can't be read: \(trouble?.localizedDescription ?? "no reason given")")
            desk?.browser?.say("\(e.title) couldn’t start")
            return
        }
        let c = WKWebExtensionContext(for: made)
        c.uniqueIdentifier = e.id
        if let base = URL(string: "webkit-extension://\(e.place)/") { c.baseURL = base }
        c.unsupportedAPIs = ["browser.runtime.connectNative", "browser.runtime.sendNativeMessage"]
        c.hasAccessToPrivateData = profile == nil
        // Only what you said yes to, also when the files ask for more.
        for p in (e.agreed + e.given).once where ExtensionManifest.known.contains(p) { c.setPermissionStatus(.grantedExplicitly, for: WKWebExtension.Permission(rawValue: p)) }
        for h in (e.agreedHosts + e.givenHosts).once { if let m = try? WKWebExtension.MatchPattern(string: h) { c.setPermissionStatus(.grantedExplicitly, for: m) } }
        do {
            sync()
            try controller.load(c)
            contexts[e.id] = c
        } catch {
            Log.line("extensions", "\(e.title) didn't start: \(error.localizedDescription)")
            desk?.browser?.say("\(e.title) couldn’t start")
            return
        }
        for t in made.errors + c.errors { Log.line("extensions", "\(e.title): \(t.localizedDescription)") }
    }

    // MARK: tabs

    /// Tabs that count as open: Today's, the saved ones with a page, and pages in windows of their own.
    private var ids: [TabID] {
        guard let browser else { return [] }
        let s = browser.state
        var out: [TabID] = []
        for i in s.spaces.indices where (s.spaces[i].kind == .private) == (profile == nil) && (profile == nil || browser.profile(of: s.spaces[i]) == profile) {
            out += (s.savedTabs(in: i) + (i == s.activeSpace ? s.shownFavorites : [])).filter { browser.loaded($0) != nil || s.spaces[i].active == $0 }
            out += s.spaces[i].today
        }
        return out.once.filter { s.tabs[$0] != nil } + browser.loose.filter { $0.value.web.configuration.webExtensionController === controller }.keys.sorted(by: >)
    }

    fileprivate var isInFront: Bool {
        guard let b = browser else { return false }
        return (b.space.kind == .private) == (profile == nil) && (profile == nil || b.profile(of: b.space) == profile)
    }

    /// WebKit gives an extension no tabs at all unless one of them is the active one, so the first stands in when a space shows none.
    fileprivate var current: ExtensionTab? {
        let here = ids
        if isInFront, let a = browser?.activeTab, here.contains(a) { return tab(a) }
        return (active.flatMap { here.contains($0) ? $0 : nil } ?? here.first).map(tab)
    }

    fileprivate var all: [ExtensionTab] { ids.map(tab) }
    fileprivate func index(of id: TabID) -> Int { ids.firstIndex(of: id) ?? 0 }

    fileprivate func tab(_ id: TabID) -> ExtensionTab {
        if let t = tabs[id] { return t }
        let t = ExtensionTab(id, self)
        tabs[id] = t
        return t
    }

    /// Tells extensions what changed since the last time.
    func sync() {
        guard browser != nil else { return }
        let now = ids, front = isInFront, a = current
        for id in order where !now.contains(id) {
            if let t = tabs.removeValue(forKey: id) { controller.__didClose(t, windowIsClosing: false) }
            seen[id] = nil
        }
        for id in now {
            let t = tab(id), s = Seen(url: t.address, title: t.name, loading: t.loads, pinned: t.pinned)
            if let was = seen[id] {
                var p = WKWebExtension.TabChangedProperties()
                if was.url != s.url { p.insert(.URL) }
                if was.title != s.title { p.insert(.title) }
                if was.loading != s.loading { p.insert(.loading) }
                if was.pinned != s.pinned { p.insert(.pinned) }
                if !p.isEmpty { controller.didChangeTabProperties(p, for: t) }
            } else { controller.didOpenTab(t) }
            seen[id] = s
        }
        order = now
        if let a, a.id != active {
            let was = active.flatMap { tabs[$0] }
            active = a.id
            controller.__didActivate(a, previousActiveTab: was)
            desk?.turn += 1
        }
        if front != focused {
            focused = front
            controller.didFocusWindow(front ? window : nil)
        }
    }

    // MARK: buttons and their popups

    func button(_ e: InstalledExtension, on id: TabID) -> ExtensionButton? {
        guard let c = contexts[e.id], let a = c.action(for: tab(id)) else { return nil }
        return ExtensionButton(id: e.id, title: e.title, label: a.label.isEmpty ? e.title : a.label, icon: a.icon(for: CGSize(width: 32, height: 32)), badge: a.badgeText, enabled: a.isEnabled)
    }

    func press(_ id: String, on page: TabID) {
        sync()
        contexts[id]?.performAction(for: tab(page))
    }

    func showOptions(_ id: String) -> Bool {
        guard let c = contexts[id], let url = c.optionsPageURL else { return false }
        return show(url, of: c)
    }

    /// An extension's own page can't be a tab: WebKit gives it a web view of its own kind. It gets a sheet.
    @discardableResult private func show(_ url: URL, of c: WKWebExtensionContext) -> Bool {
        guard let configuration = c.webViewConfiguration, let top = ExtensionDesk.top else { return false }
        let page = ExtensionPage(url, configuration: configuration, title: c.webExtension.displayName ?? "", browser: browser)
        top.present(UINavigationController(rootViewController: page), animated: true)
        return true
    }

    /// The one a context belongs to.
    private func installed(_ c: WKWebExtensionContext) -> InstalledExtension? { desk?.list.first { $0.id == c.uniqueIdentifier } }

    fileprivate struct Refused: LocalizedError { var errorDescription: String? { "Valerie doesn’t allow this." } }

    /// Opens what an extension asks for: a web page in a tab, or its own page in a sheet, which isn't one.
    fileprivate func open(_ url: URL?, active: Bool, for c: WKWebExtensionContext) -> (ExtensionTab?, (any Error)?) {
        guard let browser, let url else { return (nil, Refused()) }
        if url.scheme == c.baseURL.scheme, url.host() == c.baseURL.host() { return (nil, show(url, of: c) ? nil : Refused()) }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return (nil, Refused()) }
        let s = browser.state
        let space = isInFront ? s.activeSpace : s.spaces.indices.first { (s.spaces[$0].kind == .private) == (profile == nil) && (profile == nil || browser.profile(of: s.spaces[$0]) == profile) }
        guard let space else { return (nil, Refused()) }
        let id = browser.open(url.absoluteString, in: space, activate: active)
        // A page behind the others loads too: whoever asked for it waits for that.
        if !active { _ = browser.page(id) }
        return (tab(id), nil)
    }
}

@available(iOS 18.4, *)
extension ExtensionHost: WKWebExtensionControllerDelegate {
    func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] { [window] }
    func webExtensionController(_ controller: WKWebExtensionController, focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { isInFront ? window : nil }

    func webExtensionController(_ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        let (tab, error) = open(configuration.url, active: configuration.shouldBeActive, for: extensionContext)
        completionHandler(tab, error)
    }

    /// There's one window, so its pages become tabs.
    func webExtensionController(_ controller: WKWebExtensionController, openNewWindowUsing configuration: WKWebExtension.WindowConfiguration, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
        guard configuration.shouldBePrivate == (profile == nil), !configuration.tabURLs.isEmpty else { return completionHandler(nil, Refused()) }
        let trouble = configuration.tabURLs.prefix(10).compactMap { open($0, active: true, for: extensionContext).1 }.first
        completionHandler(trouble == nil ? window : nil, trouble)
    }

    func webExtensionController(_ controller: WKWebExtensionController, openOptionsPageFor extensionContext: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        completionHandler(extensionContext.optionsPageURL.map { show($0, of: extensionContext) } == true ? nil : Refused())
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissions permissions: Set<WKWebExtension.Permission>, in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        let can = permissions.filter { ExtensionManifest.known.contains($0.rawValue) }
        guard let e = installed(extensionContext), let desk, !can.isEmpty else { return completionHandler([], nil) }
        Task { completionHandler(await desk.allows(e, permissions: can.map(\.rawValue)) ? can : [], nil) }
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>, in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        let sites = Array(Set(urls.compactMap { $0.host() })).sorted().map { "*://\($0)/*" }
        guard let e = installed(extensionContext), let desk, !sites.isEmpty else { return completionHandler([], nil) }
        Task {
            guard await desk.allows(e, hosts: sites) else { return completionHandler([], nil) }
            for s in sites { if let m = try? WKWebExtension.MatchPattern(string: s) { extensionContext.setPermissionStatus(.grantedExplicitly, for: m) } }
            completionHandler(urls, nil)
        }
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>, in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        guard let e = installed(extensionContext), let desk else { return completionHandler([], nil) }
        Task { completionHandler(await desk.allows(e, hosts: matchPatterns.map(\.string).sorted()) ? matchPatterns : [], nil) }
    }

    func webExtensionController(_ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action, forExtensionContext context: WKWebExtensionContext) { desk?.turn += 1 }

    /// The system shows it as a sheet on a phone, and beside the bar where there's room.
    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let popup = action.popupViewController, let top = ExtensionDesk.top, popup.presentingViewController == nil else { return completionHandler(Refused()) }
        popup.popoverPresentationController?.sourceView = top.view
        popup.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 60, width: 1, height: 1)
        top.present(popup, animated: true) { completionHandler(nil) }
    }
}

/// One of your tabs, as an extension sees it.
@available(iOS 18.4, *)
final class ExtensionTab: NSObject, WKWebExtensionTab {
    let id: TabID
    private weak var host: ExtensionHost?

    init(_ id: TabID, _ host: ExtensionHost) { (self.id, self.host) = (id, host) }

    private var browser: Browser? { host?.browser }
    private var page: Page? { browser?.loaded(id) }
    fileprivate var address: URL? { page?.web.url ?? browser?.state.tabs[id].flatMap { URL(string: $0.url) } }
    fileprivate var name: String? { browser?.state.tabs[id]?.title ?? page?.web.title }
    fileprivate var loads: Bool { page?.loading == true }
    fileprivate var pinned: Bool { browser?.state.isSaved(id) == true }

    private func act(_ done: ((any Error)?) -> Void, _ run: (Browser, Page) -> Void) {
        guard let browser, id < 0 || browser.state.tabs[id] != nil, let p = page ?? (id < 0 ? nil : browser.page(id)) else { return done(ExtensionHost.Refused()) }
        run(browser, p)
        done(nil)
    }

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { host?.webExtensionController(host!.controller, openWindowsFor: context).first }
    func indexInWindow(for context: WKWebExtensionContext) -> Int { host?.index(of: id) ?? 0 }
    /// WebKit stops the app over a page that belongs to another set of extensions, or to none.
    func webView(for context: WKWebExtensionContext) -> WKWebView? { page.flatMap { $0.web.configuration.webExtensionController === host?.controller ? $0.web : nil } }
    func title(for context: WKWebExtensionContext) -> String? { name }
    func url(for context: WKWebExtensionContext) -> URL? { address }
    func isPinned(for context: WKWebExtensionContext) -> Bool { pinned }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !loads }
    func isSelected(for context: WKWebExtensionContext) -> Bool { host?.current === self }
    func shouldGrantPermissionsOnUserGesture(for context: WKWebExtensionContext) -> Bool { true }

    func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return completionHandler(host?.open(url, active: true, for: context).1) }
        act(completionHandler) { $1.load(url.absoluteString) }
    }
    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        act(completionHandler) { if fromOrigin { $1.web.reloadFromOrigin() } else { $1.reload() } }
    }
    func goBack(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) { act(completionHandler) { $1.stepBack() } }
    func goForward(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) { act(completionHandler) { $1.web.goForward() } }
    func activate(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) { act(completionHandler) { b, _ in if id >= 0 { b.go(to: id) } } }
    func setSelected(_ selected: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if selected { activate(for: context, completionHandler: completionHandler) } else { completionHandler(nil) }
    }
    /// A closed tab can be reopened, and a saved one stays in the list.
    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard id >= 0, let browser, browser.state.tabs[id] != nil else { return completionHandler(ExtensionHost.Refused()) }
        browser.close(id, quietly: true)
        completionHandler(nil)
    }
}

/// The one window that a phone has, with the tabs of a profile.
@available(iOS 18.4, *)
final class ExtensionWindow: NSObject, WKWebExtensionWindow {
    private weak var host: ExtensionHost?

    init(_ host: ExtensionHost) { self.host = host }

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { host?.all ?? [] }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { host?.current }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState { .maximized }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { host?.profile == nil }
    func frame(for context: WKWebExtensionContext) -> CGRect { UIScreen.main.bounds }
    func screenFrame(for context: WKWebExtensionContext) -> CGRect { UIScreen.main.bounds }
    func focus(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) { completionHandler(nil) }
}

/// A page of the extension itself, such as its options, in a sheet. Links to the web open as tabs.
final class ExtensionPage: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private let web: WKWebView
    private weak var browser: Browser?

    init(_ url: URL, configuration: WKWebViewConfiguration, title: String, browser: Browser?) {
        web = WKWebView(frame: .zero, configuration: configuration)
        self.browser = browser
        super.init(nibName: nil, bundle: nil)
        self.title = title
        (web.navigationDelegate, web.uiDelegate) = (self, self)
        web.load(URLRequest(url: url))
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func loadView() { view = web }

    private func toTab(_ url: URL) {
        dismiss(animated: true) { [browser] in browser?.sheet = nil; browser?.open(url.absoluteString) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard action.targetFrame?.isMainFrame == true, let url = action.request.url, ["http", "https"].contains(url.scheme ?? "") else { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        toTab(url)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, ["http", "https"].contains(url.scheme ?? "") { toTab(url) }
        return nil
    }

    func webViewDidClose(_ webView: WKWebView) { dismiss(animated: true) }
}
#endif
#if canImport(UIKit)
import SwiftUI
import ValerieCore
import WebKit

/// What you're asked before an extension is added.
struct ExtensionQuestion: Identifiable, Equatable {
    var id: String { new.place }
    var new: InstalledExtension
    var limits: [String]
    /// The version you have, when this is another one of it.
    var old: InstalledExtension?
}

/// An extension's button for the page that's open.
struct ExtensionButton: Identifiable {
    var id: String
    var title: String
    var label: String
    var icon: UIImage?
    var badge: String
    var enabled: Bool
}

/// The web extensions on this device, which WebKit runs from iOS 18.4 on. Before that, and while the setting is off, nothing here does
/// anything. The parts that need the newer system are in `ExtensionHost`, held as plain objects so that the app opens on older ones.
@Observable final class ExtensionDesk {
    private(set) var list: [InstalledExtension] = []
    var asking: ExtensionQuestion?
    private(set) var offers: [ExtensionOffer] = []
    /// Why the marketplace shows nothing; nil while it's being read or when it was.
    private(set) var offersTrouble: String?
    private(set) var offersRead = false
    /// What went wrong with the last one you tried to add.
    var trouble: String?
    /// The marketplace name of the one that's on its way, or "file".
    private(set) var adding: String?
    /// Goes up when a button, its badge or what runs has changed.
    fileprivate(set) var turn = 0

    @ObservationIgnored fileprivate weak var browser: Browser?
    /// By profile; private tabs have their own under "".
    @ObservationIgnored private var hosts: [String: AnyObject] = [:]
    @ObservationIgnored private var telling = false
    /// What an extension asked for and didn't get, until Valerie closes: it isn't asked for over and over.
    @ObservationIgnored private var refused: [String: Int] = [:]
    @ObservationIgnored private var lastAnswer: Task<Bool, Never>?

    init(_ browser: Browser) { self.browser = browser }

    static var hasEngine: Bool { if #available(iOS 18.4, *) { true } else { false } }
    var works: Bool { Self.hasEngine && browser?.config.mobile.extensions == true }
    var anyOn: Bool { works && list.contains(where: \.on) }

    private var folder: URL? { browser?.store.folder.appending(path: "extensions") }
    fileprivate func files(of e: InstalledExtension) -> URL? { folder?.appending(path: e.place) }

    // MARK: what's here

    func load() {
        guard let browser else { return }
        list = browser.store.load([InstalledExtension].self, "extensions.json") ?? []
        // What an app that was stopped in the middle left behind, but only once the list is known.
        guard !browser.store.waitsForUnlock, let folder else { return }
        let kept = Set(list.map(\.place))
        Task.detached(priority: .utility) {
            for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where !kept.contains(f.lastPathComponent) { try? FileManager.default.removeItem(at: f) }
        }
    }

    private func keep(_ change: (inout [InstalledExtension]) -> Void) {
        change(&list)
        browser?.store.save(list, "extensions.json")
        refresh()
    }

    func set(_ id: String, on: Bool) { keep { l in if let i = l.firstIndex(where: { $0.id == id }) { l[i].on = on } } }
    func set(_ id: String, inPrivate: Bool) { keep { l in if let i = l.firstIndex(where: { $0.id == id }) { l[i].inPrivate = inPrivate } } }

    func remove(_ id: String) {
        guard let e = list.first(where: { $0.id == id }) else { return }
        keep { $0.removeAll { $0.id == id } }
        if #available(iOS 18.4, *) { erase(id) }
        if let f = files(of: e) { try? FileManager.default.removeItem(at: f) }
        browser?.feel(.snap)
        browser?.say("\(e.title) removed")
    }

    /// What it saved goes with it, in every profile, also when it was off or a profile wasn't used since the start.
    @available(iOS 18.4, *) private func erase(_ id: String) {
        guard let browser else { return }
        let types = WKWebExtensionController.allExtensionDataTypes
        for p in browser.state.spaces.filter({ $0.kind != .private }).map(browser.profile).once {
            let c = (hosts[p] as? ExtensionHost)?.controller ?? ExtensionHost(self, profile: p, store: browser.engine.store(profile: p)).controller
            c.fetchDataRecords(ofTypes: types) { records in
                let his = records.filter { $0.uniqueIdentifier == id }
                if !his.isEmpty { c.removeData(ofTypes: types, from: his) {} }
            }
        }
    }

    // MARK: adding one

    /// Nothing runs before you've read what it can do and said yes.
    func add(file: URL) {
        add("file") {
            let opened = file.startAccessingSecurityScopedResource()
            defer { if opened { file.stopAccessingSecurityScopedResource() } }
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size <= ZipArchive.Limits().archive else { throw ExtensionProblem.tooBig }
            let data = try Data(contentsOf: file)
            return { try ZipArchive(data).unpackExtension(to: $0) }
        }
    }

    func add(_ offer: ExtensionOffer) {
        add(offer.name, offer: offer) {
            var files: [(String, Data)] = [], total = 0
            let limits = ZipArchive.Limits()
            for f in offer.files {
                let data = try f.checked(try await Self.fetch(f.url, atMost: limits.file))
                total += data.count
                guard total <= limits.total else { throw ExtensionProblem.tooBig }
                files.append((f.path, data))
            }
            let all = files
            return { folder in for (path, data) in all { try ExtensionFiles.write(data, path, in: folder) } }
        }
    }

    private func add(_ name: String, offer: ExtensionOffer? = nil, _ get: @escaping @concurrent @Sendable () async throws -> (@Sendable (URL) throws -> Void)) {
        guard works, adding == nil, let folder else { return }
        (adding, trouble) = (name, nil)
        Task {
            defer { adding = nil }
            let place = UUID().uuidString.lowercased(), to = folder.appending(path: place)
            do {
                let manifest = try await Task.detached {
                    let write = try await get()
                    try write(to)
                    return try ExtensionManifest.prepare(to)
                }.value
                let old = offer.flatMap { o in list.first { $0.market == o.name } }, stamp = offer?.stamp ?? ""
                let new = old?.updated(manifest, place: place, stamp: stamp) ?? InstalledExtension(manifest, place: place, market: offer?.name, stamp: stamp)
                asking = ExtensionQuestion(new: new, limits: manifest.limits, old: old)
            } catch {
                try? FileManager.default.removeItem(at: to)
                Log.line("extensions", "couldn't add \(name): \(error)")
                trouble = (error as? ExtensionProblem)?.errorDescription ?? error.localizedDescription
                browser?.feel(.failed)
            }
        }
    }

    func answer(_ q: ExtensionQuestion, yes: Bool) {
        guard asking == q else { return }
        asking = nil
        let drop = yes ? q.old : q.new
        if yes {
            keep { l in
                if let i = l.firstIndex(where: { $0.id == q.new.id }) { l[i] = q.new } else { l.append(q.new) }
            }
            browser?.feel(.done)
        }
        if let drop, let f = files(of: drop) { try? FileManager.default.removeItem(at: f) }
    }

    // MARK: the marketplace

    func readOffers() async {
        guard works, let index = browser?.config.marketplaceIndex, index.hasPrefix("https://") else { offersTrouble = "The marketplace is switched off."; return }
        do {
            offers = try ExtensionOffer.list(try await Self.fetch(index, atMost: 5 << 20))
            (offersRead, offersTrouble) = (true, nil)
        } catch {
            Log.line("extensions", "couldn't read the marketplace: \(error)")
            offersTrouble = ExtensionProblem.noList.errorDescription
        }
    }

    /// To a file first, so that a server which never stops sending can't fill the memory.
    @concurrent private nonisolated static func fetch(_ address: String, atMost most: Int) async throws -> Data {
        guard let url = URL(string: address), url.scheme == "https" else { throw ExtensionProblem.noList }
        let (file, response) = try await URLSession(configuration: .ephemeral).download(from: url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max <= most else { throw ExtensionProblem.tooBig }
        return try Data(contentsOf: file)
    }

    // MARK: running them

    /// What a page needs to have extensions, or nil: no extension is on for it, so that WebKit does nothing at all for them.
    func controller(profile: String?) -> AnyObject? {
        guard #available(iOS 18.4, *), let browser, works else { return nil }
        if let h = hosts[profile ?? ""] as? ExtensionHost { return h.controller }
        guard list.contains(where: { $0.on && (profile != nil || $0.inPrivate) }) else { return nil }
        let h = ExtensionHost(self, profile: profile, store: profile.map(browser.engine.store) ?? browser.engine.privateDataStore())
        hosts[profile ?? ""] = h
        h.apply(list)
        return h.controller
    }

    /// Brings what runs in line with the list and the setting. Pages made before the first extension are made again, where they were.
    func refresh() {
        guard #available(iOS 18.4, *), let browser else { return }
        if !works { hosts.values.compactMap { $0 as? ExtensionHost }.forEach { $0.apply([]) }; hosts = [:] }
        hosts.values.compactMap { $0 as? ExtensionHost }.forEach { $0.apply(list) }
        browser.remake { p in
            let hidden = browser.isPrivate(p.id), space = browser.state.place(of: p.id).map { browser.state.spaces[$0.space] } ?? browser.space
            return (p.web.configuration.webExtensionController == nil) != (self.controller(profile: hidden ? nil : browser.profile(of: space)) == nil)
        }
        turn += 1
    }

    /// Extensions are there before the page is, but never keep it waiting for long.
    func ready(for web: WKWebView) async {
        guard #available(iOS 18.4, *), let h = host(of: web) else { return }
        for _ in 0..<40 where h.starting { try? await Task.sleep(for: .milliseconds(50)) }
    }

    func forgetPrivate() { hosts[""] = nil }

    @available(iOS 18.4, *) private func host(of web: WKWebView) -> ExtensionHost? {
        guard let c = web.configuration.webExtensionController else { return nil }
        return hosts.values.compactMap { $0 as? ExtensionHost }.first { $0.controller === c }
    }

    /// Tabs changed. Several changes in one go are told as one.
    func tabsChanged() {
        guard !hosts.isEmpty, !telling else { return }
        telling = true
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            telling = false
            if #available(iOS 18.4, *) { hosts.values.compactMap { $0 as? ExtensionHost }.forEach { $0.sync() } }
        }
    }

    /// Their buttons for the page on screen.
    var buttons: [ExtensionButton] {
        _ = turn
        guard #available(iOS 18.4, *), let p = browser?.activePage, let h = host(of: p.web) else { return [] }
        return list.filter(\.on).compactMap { h.button($0, on: p.id) }
    }

    func press(_ id: String) {
        guard #available(iOS 18.4, *), let p = browser?.activePage, let h = host(of: p.web) else { return }
        h.press(id, on: p.id)
    }

    func openOptions(_ id: String) {
        guard #available(iOS 18.4, *) else { return }
        let running = hosts.sorted { $0.key > $1.key }.compactMap { $0.value as? ExtensionHost }
        if !running.contains(where: { $0.showOptions(id) }) { browser?.say("Open a web page first, then try again") }
    }

    func hasOptions(_ id: String) -> Bool {
        guard let e = list.first(where: { $0.id == id }), let f = files(of: e) else { return false }
        return (try? ExtensionManifest(folder: f))?.hasOptions == true
    }

    func limits(_ id: String) -> [String] {
        guard let e = list.first(where: { $0.id == id }), let f = files(of: e) else { return [] }
        return (try? ExtensionManifest(folder: f))?.limits ?? []
    }

    // MARK: asking for more

    /// Asks about one thing at a time. "Don't Allow" is what stands out, and after two of those it isn't asked again until Valerie closes.
    fileprivate func allows(_ e: InstalledExtension, permissions: [String] = [], hosts: [String] = []) async -> Bool {
        let wish = "\(e.id) \(permissions.sorted()) \(hosts.sorted())"
        let before = lastAnswer
        let answer = Task { [weak self] () -> Bool in
            _ = await before?.value
            guard let self, refused[wish, default: 0] < 2, list.contains(where: { $0.id == e.id && $0.on }) else { return false }
            let yes = await ask(e, ExtensionManifest.access(permissions: permissions, hosts: hosts))
            if yes {
                list.firstIndex { $0.id == e.id }.map { i in
                    list[i].given = (list[i].given + permissions).once
                    list[i].givenHosts = (list[i].givenHosts + hosts).once
                }
                browser?.store.save(list, "extensions.json")
            } else { refused[wish, default: 0] += 1 }
            return yes
        }
        lastAnswer = answer
        return await answer.value
    }

    private func ask(_ e: InstalledExtension, _ wants: [String]) async -> Bool {
        guard let top = Self.top else { return false }
        let a = UIAlertController(title: "Let \(e.title) do more?", message: "It asks to:\n" + wants.map { "• \($0)" }.joined(separator: "\n"), preferredStyle: .alert)
        var said: Bool?
        let no = UIAlertAction(title: "Don’t Allow", style: .cancel) { _ in said = false }
        a.addAction(no)
        a.addAction(UIAlertAction(title: "Allow", style: .default) { _ in said = true })
        a.preferredAction = no
        top.present(a, animated: true)
        // It can also go away unanswered, with the popup under it.
        var gone = 0
        while said == nil, gone < 5 {
            try? await Task.sleep(for: .milliseconds(100))
            gone = a.presentingViewController == nil ? gone + 1 : 0
        }
        return said == true
    }

    /// The controller that lies over everything else, where a question or a popup can go.
    fileprivate static var top: UIViewController? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.filter { $0.activationState == .foregroundActive }.flatMap(\.windows)
        guard var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController else { return nil }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

extension Browser {
    /// Adds a .zip file as if you had picked it: it asks first.
    public func addExtension(from file: URL) {
        sheet = .extensions
        extensions.add(file: file)
    }
}

// MARK: - iOS 18.4 and later

/// The extensions of one profile, with its cookies, or those of private tabs. Everything they see of Valerie is in this file: tabs with
/// their addresses and titles, and the pages themselves where they may.
@available(iOS 18.4, *)
final class ExtensionHost: NSObject {
    let controller: WKWebExtensionController
    fileprivate let profile: String?
    fileprivate weak var desk: ExtensionDesk?
    private var contexts: [String: WKWebExtensionContext] = [:]
    /// Which version of each runs or is about to.
    private var places: [String: String] = [:]
    private var opening = 0
    var starting: Bool { opening > 0 }

    private struct Seen: Equatable { var url: URL?, title: String?, loading: Bool, pinned: Bool }
    private lazy var window = ExtensionWindow(self)
    private var tabs: [TabID: ExtensionTab] = [:]
    private var seen: [TabID: Seen] = [:]
    private var order: [TabID] = []
    private var active: TabID?
    private var focused = false

    init(_ desk: ExtensionDesk, profile: String?, store: WKWebsiteDataStore) {
        (self.desk, self.profile) = (desk, profile)
        // Its own number for a profile, as the store has. What private ones keep goes with the last private tab.
        let c = profile.map { WKWebExtensionController.Configuration(identifier: Engine.id("valerie-extensions:\($0)")) } ?? .nonPersistent()
        let pages = WKWebViewConfiguration()
        pages.websiteDataStore = store
        pages.applicationNameForUserAgent = Engine.userAgentName
        c.webViewConfiguration = pages
        c.defaultWebsiteDataStore = store
        controller = WKWebExtensionController(configuration: c)
        super.init()
        controller.delegate = self
    }

    fileprivate var browser: Browser? { desk?.browser }

    // MARK: starting and stopping

    func apply(_ list: [InstalledExtension]) {
        let want = list.filter { $0.on && (profile != nil || $0.inPrivate) }
        for (id, place) in places where !want.contains(where: { $0.id == id && $0.place == place }) { stop(id) }
        for e in want where places[e.id] == nil {
            places[e.id] = e.place
            opening += 1
            Task {
                await start(e)
                opening -= 1
                desk?.turn += 1
            }
        }
    }

    private func stop(_ id: String) {
        places[id] = nil
        guard let c = contexts.removeValue(forKey: id) else { return }
        do { try controller.unload(c) } catch { Log.line("extensions", "couldn't stop one: \(error.localizedDescription)") }
    }

    private func start(_ e: InstalledExtension) async {
        guard let files = desk?.files(of: e) else { return }
        // By the names it has in Objective-C: the Swift ones need a library that iOS 18 and older don't have, and the app wouldn't open there.
        let (made, trouble) = await withCheckedContinuation { done in
            WKWebExtension.__extension(withResourceBaseURL: files) { x, error in done.resume(returning: (x, error)) }
        }
        guard places[e.id] == e.place else { return }
        guard let made else {
            Log.line("extensions", "\(e.title) can't be read: \(trouble?.localizedDescription ?? "no reason given")")
            desk?.browser?.say("\(e.title) couldn’t start")
            return
        }
        let c = WKWebExtensionContext(for: made)
        c.uniqueIdentifier = e.id
        if let base = URL(string: "webkit-extension://\(e.place)/") { c.baseURL = base }
        c.unsupportedAPIs = ["browser.runtime.connectNative", "browser.runtime.sendNativeMessage"]
        c.hasAccessToPrivateData = profile == nil
        // Only what you said yes to, also when the files ask for more.
        for p in (e.agreed + e.given).once where ExtensionManifest.known.contains(p) { c.setPermissionStatus(.grantedExplicitly, for: WKWebExtension.Permission(rawValue: p)) }
        for h in (e.agreedHosts + e.givenHosts).once { if let m = try? WKWebExtension.MatchPattern(string: h) { c.setPermissionStatus(.grantedExplicitly, for: m) } }
        do {
            sync()
            try controller.load(c)
            contexts[e.id] = c
        } catch {
            Log.line("extensions", "\(e.title) didn't start: \(error.localizedDescription)")
            desk?.browser?.say("\(e.title) couldn’t start")
            return
        }
        for t in made.errors + c.errors { Log.line("extensions", "\(e.title): \(t.localizedDescription)") }
    }

    // MARK: tabs

    /// Tabs that count as open: Today's, the saved ones with a page, and pages in windows of their own.
    private var ids: [TabID] {
        guard let browser else { return [] }
        let s = browser.state
        var out: [TabID] = []
        for i in s.spaces.indices where (s.spaces[i].kind == .private) == (profile == nil) && (profile == nil || browser.profile(of: s.spaces[i]) == profile) {
            out += (s.savedTabs(in: i) + (i == s.activeSpace ? s.shownFavorites : [])).filter { browser.loaded($0) != nil || s.spaces[i].active == $0 }
            out += s.spaces[i].today
        }
        return out.once.filter { s.tabs[$0] != nil } + browser.loose.filter { $0.value.web.configuration.webExtensionController === controller }.keys.sorted(by: >)
    }

    fileprivate var isInFront: Bool {
        guard let b = browser else { return false }
        return (b.space.kind == .private) == (profile == nil) && (profile == nil || b.profile(of: b.space) == profile)
    }

    /// WebKit gives an extension no tabs at all unless one of them is the active one, so the first stands in when a space shows none.
    fileprivate var current: ExtensionTab? {
        let here = ids
        if isInFront, let a = browser?.activeTab, here.contains(a) { return tab(a) }
        return (active.flatMap { here.contains($0) ? $0 : nil } ?? here.first).map(tab)
    }

    fileprivate var all: [ExtensionTab] { ids.map(tab) }
    fileprivate func index(of id: TabID) -> Int { ids.firstIndex(of: id) ?? 0 }

    fileprivate func tab(_ id: TabID) -> ExtensionTab {
        if let t = tabs[id] { return t }
        let t = ExtensionTab(id, self)
        tabs[id] = t
        return t
    }

    /// Tells extensions what changed since the last time.
    func sync() {
        guard browser != nil else { return }
        let now = ids, front = isInFront, a = current
        for id in order where !now.contains(id) {
            if let t = tabs.removeValue(forKey: id) { controller.__didClose(t, windowIsClosing: false) }
            seen[id] = nil
        }
        for id in now {
            let t = tab(id), s = Seen(url: t.address, title: t.name, loading: t.loads, pinned: t.pinned)
            if let was = seen[id] {
                var p = WKWebExtension.TabChangedProperties()
                if was.url != s.url { p.insert(.URL) }
                if was.title != s.title { p.insert(.title) }
                if was.loading != s.loading { p.insert(.loading) }
                if was.pinned != s.pinned { p.insert(.pinned) }
                if !p.isEmpty { controller.didChangeTabProperties(p, for: t) }
            } else { controller.didOpenTab(t) }
            seen[id] = s
        }
        order = now
        if let a, a.id != active {
            let was = active.flatMap { tabs[$0] }
            active = a.id
            controller.__didActivate(a, previousActiveTab: was)
            desk?.turn += 1
        }
        if front != focused {
            focused = front
            controller.didFocusWindow(front ? window : nil)
        }
    }

    // MARK: buttons and their popups

    func button(_ e: InstalledExtension, on id: TabID) -> ExtensionButton? {
        guard let c = contexts[e.id], let a = c.action(for: tab(id)) else { return nil }
        return ExtensionButton(id: e.id, title: e.title, label: a.label.isEmpty ? e.title : a.label, icon: a.icon(for: CGSize(width: 32, height: 32)), badge: a.badgeText, enabled: a.isEnabled)
    }

    func press(_ id: String, on page: TabID) {
        sync()
        contexts[id]?.performAction(for: tab(page))
    }

    func showOptions(_ id: String) -> Bool {
        guard let c = contexts[id], let url = c.optionsPageURL else { return false }
        return show(url, of: c)
    }

    /// An extension's own page can't be a tab: WebKit gives it a web view of its own kind. It gets a sheet.
    @discardableResult private func show(_ url: URL, of c: WKWebExtensionContext) -> Bool {
        guard let configuration = c.webViewConfiguration, let top = ExtensionDesk.top else { return false }
        let page = ExtensionPage(url, configuration: configuration, title: c.webExtension.displayName ?? "", browser: browser)
        top.present(UINavigationController(rootViewController: page), animated: true)
        return true
    }

    /// The one a context belongs to.
    private func installed(_ c: WKWebExtensionContext) -> InstalledExtension? { desk?.list.first { $0.id == c.uniqueIdentifier } }

    fileprivate struct Refused: LocalizedError { var errorDescription: String? { "Valerie doesn’t allow this." } }

    /// Opens what an extension asks for: a web page in a tab, or its own page in a sheet, which isn't one.
    fileprivate func open(_ url: URL?, active: Bool, for c: WKWebExtensionContext) -> (ExtensionTab?, (any Error)?) {
        guard let browser, let url else { return (nil, Refused()) }
        if url.scheme == c.baseURL.scheme, url.host() == c.baseURL.host() { return (nil, show(url, of: c) ? nil : Refused()) }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return (nil, Refused()) }
        let s = browser.state
        let space = isInFront ? s.activeSpace : s.spaces.indices.first { (s.spaces[$0].kind == .private) == (profile == nil) && (profile == nil || browser.profile(of: s.spaces[$0]) == profile) }
        guard let space else { return (nil, Refused()) }
        let id = browser.open(url.absoluteString, in: space, activate: active)
        // A page behind the others loads too: whoever asked for it waits for that.
        if !active { _ = browser.page(id) }
        return (tab(id), nil)
    }
}

@available(iOS 18.4, *)
extension ExtensionHost: WKWebExtensionControllerDelegate {
    func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] { [window] }
    func webExtensionController(_ controller: WKWebExtensionController, focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { isInFront ? window : nil }

    func webExtensionController(_ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        let (tab, error) = open(configuration.url, active: configuration.shouldBeActive, for: extensionContext)
        completionHandler(tab, error)
    }

    /// There's one window, so its pages become tabs.
    func webExtensionController(_ controller: WKWebExtensionController, openNewWindowUsing configuration: WKWebExtension.WindowConfiguration, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
        guard configuration.shouldBePrivate == (profile == nil), !configuration.tabURLs.isEmpty else { return completionHandler(nil, Refused()) }
        let trouble = configuration.tabURLs.prefix(10).compactMap { open($0, active: true, for: extensionContext).1 }.first
        completionHandler(trouble == nil ? window : nil, trouble)
    }

    func webExtensionController(_ controller: WKWebExtensionController, openOptionsPageFor extensionContext: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        completionHandler(extensionContext.optionsPageURL.map { show($0, of: extensionContext) } == true ? nil : Refused())
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissions permissions: Set<WKWebExtension.Permission>, in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        let can = permissions.filter { ExtensionManifest.known.contains($0.rawValue) }
        guard let e = installed(extensionContext), let desk, !can.isEmpty else { return completionHandler([], nil) }
        Task { completionHandler(await desk.allows(e, permissions: can.map(\.rawValue)) ? can : [], nil) }
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>, in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        let sites = Array(Set(urls.compactMap { $0.host() })).sorted().map { "*://\($0)/*" }
        guard let e = installed(extensionContext), let desk, !sites.isEmpty else { return completionHandler([], nil) }
        Task {
            guard await desk.allows(e, hosts: sites) else { return completionHandler([], nil) }
            for s in sites { if let m = try? WKWebExtension.MatchPattern(string: s) { extensionContext.setPermissionStatus(.grantedExplicitly, for: m) } }
            completionHandler(urls, nil)
        }
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>, in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        guard let e = installed(extensionContext), let desk else { return completionHandler([], nil) }
        Task { completionHandler(await desk.allows(e, hosts: matchPatterns.map(\.string).sorted()) ? matchPatterns : [], nil) }
    }

    func webExtensionController(_ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action, forExtensionContext context: WKWebExtensionContext) { desk?.turn += 1 }

    /// The system shows it as a sheet on a phone, and beside the bar where there's room.
    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let popup = action.popupViewController, let top = ExtensionDesk.top, popup.presentingViewController == nil else { return completionHandler(Refused()) }
        popup.popoverPresentationController?.sourceView = top.view
        popup.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 60, width: 1, height: 1)
        top.present(popup, animated: true) { completionHandler(nil) }
    }
}

/// One of your tabs, as an extension sees it.
@available(iOS 18.4, *)
final class ExtensionTab: NSObject, WKWebExtensionTab {
    let id: TabID
    private weak var host: ExtensionHost?

    init(_ id: TabID, _ host: ExtensionHost) { (self.id, self.host) = (id, host) }

    private var browser: Browser? { host?.browser }
    private var page: Page? { browser?.loaded(id) }
    fileprivate var address: URL? { page?.web.url ?? browser?.state.tabs[id].flatMap { URL(string: $0.url) } }
    fileprivate var name: String? { browser?.state.tabs[id]?.title ?? page?.web.title }
    fileprivate var loads: Bool { page?.loading == true }
    fileprivate var pinned: Bool { browser?.state.isSaved(id) == true }

    private func act(_ done: ((any Error)?) -> Void, _ run: (Browser, Page) -> Void) {
        guard let browser, id < 0 || browser.state.tabs[id] != nil, let p = page ?? (id < 0 ? nil : browser.page(id)) else { return done(ExtensionHost.Refused()) }
        run(browser, p)
        done(nil)
    }

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { host?.webExtensionController(host!.controller, openWindowsFor: context).first }
    func indexInWindow(for context: WKWebExtensionContext) -> Int { host?.index(of: id) ?? 0 }
    /// WebKit stops the app over a page that belongs to another set of extensions, or to none.
    func webView(for context: WKWebExtensionContext) -> WKWebView? { page.flatMap { $0.web.configuration.webExtensionController === host?.controller ? $0.web : nil } }
    func title(for context: WKWebExtensionContext) -> String? { name }
    func url(for context: WKWebExtensionContext) -> URL? { address }
    func isPinned(for context: WKWebExtensionContext) -> Bool { pinned }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !loads }
    func isSelected(for context: WKWebExtensionContext) -> Bool { host?.current === self }
    func shouldGrantPermissionsOnUserGesture(for context: WKWebExtensionContext) -> Bool { true }

    func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return completionHandler(host?.open(url, active: true, for: context).1) }
        act(completionHandler) { $1.load(url.absoluteString) }
    }
    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        act(completionHandler) { if fromOrigin { $1.web.reloadFromOrigin() } else { $1.reload() } }
    }
    func goBack(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) { act(completionHandler) { $1.stepBack() } }
    func goForward(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) { act(completionHandler) { $1.web.goForward() } }
    func activate(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) { act(completionHandler) { b, _ in if id >= 0 { b.go(to: id) } } }
    func setSelected(_ selected: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if selected { activate(for: context, completionHandler: completionHandler) } else { completionHandler(nil) }
    }
    /// A closed tab can be reopened, and a saved one stays in the list.
    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard id >= 0, let browser, browser.state.tabs[id] != nil else { return completionHandler(ExtensionHost.Refused()) }
        browser.close(id, quietly: true)
        completionHandler(nil)
    }
}

/// The one window that a phone has, with the tabs of a profile.
@available(iOS 18.4, *)
final class ExtensionWindow: NSObject, WKWebExtensionWindow {
    private weak var host: ExtensionHost?

    init(_ host: ExtensionHost) { self.host = host }

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { host?.all ?? [] }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { host?.current }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState { .maximized }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { host?.profile == nil }
    func frame(for context: WKWebExtensionContext) -> CGRect { UIScreen.main.bounds }
    func screenFrame(for context: WKWebExtensionContext) -> CGRect { UIScreen.main.bounds }
    func focus(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) { completionHandler(nil) }
}

/// A page of the extension itself, such as its options, in a sheet. Links to the web open as tabs.
final class ExtensionPage: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private let web: WKWebView
    private weak var browser: Browser?

    init(_ url: URL, configuration: WKWebViewConfiguration, title: String, browser: Browser?) {
        web = WKWebView(frame: .zero, configuration: configuration)
        self.browser = browser
        super.init(nibName: nil, bundle: nil)
        self.title = title
        (web.navigationDelegate, web.uiDelegate) = (self, self)
        web.load(URLRequest(url: url))
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func loadView() { view = web }

    private func toTab(_ url: URL) {
        dismiss(animated: true) { [browser] in browser?.sheet = nil; browser?.open(url.absoluteString) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard action.targetFrame?.isMainFrame == true, let url = action.request.url, ["http", "https"].contains(url.scheme ?? "") else { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        toTab(url)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, ["http", "https"].contains(url.scheme ?? "") { toTab(url) }
        return nil
    }

    func webViewDidClose(_ webView: WKWebView) { dismiss(animated: true) }
}
#endif
