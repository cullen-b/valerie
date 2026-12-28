#if canImport(UIKit)
import Observation
import SwiftUI
import ValerieCore
import WebKit

/// The app's model: the tabs and spaces, the pages that are loaded, and what's open on top of them.
@Observable public final class Browser {
    enum Sheet: Identifiable, Equatable {
        case settings, spaceColors, space, sync, scanner, voice, downloads, defaultBrowser, customize, filter, compare, askPage, pageTools, reader, readingList, history, passwords, extensions, sendTab, watching, report, usage, importing
        var id: Self { self }
    }

    struct Toast: Equatable {
        var id = UUID()
        var text: String
        var label: String?
        var run: () -> Void = {}
        static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
    }

    private(set) var state = BrowserState()
    /// The settings, with what you changed about the spaces here on top.
    private(set) var config = AppConfig.standard
    /// The settings as a computer wrote them.
    private(set) var base = AppConfig.standard
    /// The spaces you made, renamed and removed here, until the settings that sync have them.
    private(set) var edits = SpaceEdits() { didSet { if edits != oldValue { store.save(edits, "spaces.json") } } }
    private(set) var history = History()
    /// Other devices' tabs as last read, so they're there before the first sync of the day.
    private(set) var devices: [DeviceTabs] = []
    /// What another app sent to be imported, until you've said what to do with it. Only in memory: it has passwords in it.
    var handedOver: BrowserExport? { didSet { handedOverID = UUID() } }
    private(set) var handedOverID = UUID()
    let autofill = AutoFillDesk()
    var device = DeviceSettings() { didSet { if device != oldValue { store.save(device, "device.json"); updateBlocking(); if device.welcomed, !oldValue.welcomed { tellCameSoon() } } } }
    /// What you asked your computer's AI to change, and the code that you let run here.
    var asks = Asks() { didSet { if asks != oldValue { store.save(asks, "asks.json") } } }
    /// The colors you picked for spaces here, until the settings that sync have them.
    var colors = SpaceColors() { didSet { if colors != oldValue { store.save(colors, "colors.json") } } }
    /// The space whose look you're changing: what's around it wears that.
    var coloring: String?
    /// The name you're asked for, and the space you're asked about before it goes.
    var naming: SpaceNaming?
    var removingSpace: String?
    /// What you held for "Change This…", in words.
    var askAbout = ""
    /// A message for the usage numbers is on its way (Views/UsageNumbers.swift).
    @ObservationIgnored var counting = false
    /// What you wrote in "Report a Bug", until it's sent.
    var reportDraft = ""
    /// What the filter's sheet starts with.
    @ObservationIgnored var filterText = ""
    /// The tab you're sending to another device.
    var sendingTab: TabID?
    @ObservationIgnored var isSending = false
    /// What the copy of `state.mail` on disk says.
    @ObservationIgnored private var mailCopied: Mail?
    /// The last tabs you compared, until you start over or the app closes.
    var comparison: Comparison?
    /// The article in the reader.
    var reading: Article?
    var readingList = ReadingList() { didSet { if readingList != oldValue { store.save(readingList, "reading.json") } } }
    var translating: TranslationJob?
    /// You left Valerie with private tabs open; they show again once you've proved it's you.
    var privateLocked = false { didSet { if oldValue, !privateLocked { tellCameSoon() } } }
    @ObservationIgnored var unlocking = false
    /// Spaces with a lock are hidden: from the start, and again whenever you leave Valerie.
    var spacesLocked = true { didSet { if oldValue, !spacesLocked { tellCameSoon() } } }
    /// Sites that you opened although a filter list blocks them, until Valerie closes.
    @ObservationIgnored var passed: Set<String> = []
    var gridOpen = false
    /// The website that you're asked about before it's forgotten.
    var forgetting: String?

    var sheet: Sheet? { didSet { if sheet != nil { endWait() } else { coloring = nil; logins?.lock(); tellCameSoon() } } }
    var commandBar: CommandBarMode? { didSet { if commandBar != nil { endWait() } else if oldValue != nil { tellCameSoon() } } }
    /// The control you just tapped, for a quick second tap.
    @ObservationIgnored var tapped: FirstTap?
    /// The tab you just tapped, while a second tap can still come; its row stays lit.
    var waiting: TabID?
    @ObservationIgnored var wait: TabWait?
    /// Where and when a finger last came down.
    @ObservationIgnored var touch = (at: CGPoint.zero, when: TimeInterval(0))
    var drawerOpen = false
    /// Goes up when the sheet or the sidebar has stopped moving.
    var listsStopped = 0
    @ObservationIgnored private(set) lazy var tips = TipJar(self)
    /// The setup just ended, and its tour is still on.
    @ObservationIgnored var settingUp = false
    /// Tabs are being closed one after another: the list keeps its height, so the next one comes to your finger.
    private(set) var closingTabs = false
    @ObservationIgnored private var closingEnds: Task<Void, Never>?
    /// How many points of the tabs sheet show while a finger holds it; nil when it rests.
    var drawerPull: CGFloat? {
        didSet { if drawerSwipe.moved(past: drawerPull.map { ($0 > drawerExtent * 0.5) != drawerOpen } ?? false) { feel(.threshold) } }
    }
    @ObservationIgnored private var drawerSwipe = Crossing()
    @ObservationIgnored private var sidebarSwipe = Crossing()
    @ObservationIgnored private var spaceSwipe = Crossing()
    @ObservationIgnored private var spaceEnd = Crossing()
    /// How tall (or wide, at the side) the sheet is when it's open.
    @ObservationIgnored var drawerExtent: CGFloat = 400
    /// Where it comes from.
    @ObservationIgnored var drawerEdge = StageLayout.Edge.bottom
    /// How much of the sidebar shows while it moves, from 0 to 1; nil when it rests. Only `SidebarSlides` may read this in a view: whatever
    /// else does is worked out and laid out again at each step of the finger.
    private(set) var sidebarPull: CGFloat? { didSet { if (sidebarPull != nil) != sidebarSlides { sidebarSlides = sidebarPull != nil } } }
    /// The sidebar is between its two places. It and the page keep one layout meanwhile, and only move.
    private(set) var sidebarSlides = false
    @ObservationIgnored private var sidebarMove = 0
    /// Whether the window is "wide" or "tall": each remembers its own choice.
    var shape = "wide"
    /// The window has room both ways, as on an iPad or an open iPhone Duo.
    var roomy = false { didSet { if oldValue != roomy { for p in pages.values { p.setAgent() } } } }
    /// The same straight from the system: the first page loads before a view has said so.
    private static var isRoomy: Bool {
        let t = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.traitCollection
        return t?.horizontalSizeClass == .regular && t?.verticalSizeClass == .regular
    }
    private var opensDesktop: Bool { config.mobile.unfoldedDesktop && UIDevice.current.userInterfaceIdiom == .phone && Self.isRoomy }
    /// Whether the tab's pages load as they do on a computer.
    func isDesktop(_ id: TabID) -> Bool { state.tabs[id].map { $0.desktopSite || opensDesktop && $0.mobileSite != true } ?? false }

    /// The reader has the whole screen, so that the middle of a book is the fold. A sheet can't: iOS picks its size on an iPhone Duo.
    /// Decided as it opens, so that turning or folding doesn't close it.
    private(set) var readerCovers = false
    func showReader() { (readerCovers, sheet) = (roomy, .reader) }

    var leftHanded: Bool { device.leftHanded ?? config.mobile.leftHanded }
    var sidebarSide: MobileConfig.Side { leftHanded ? .left : config.mobile.sidebarSide }
    /// The tab or folder you're dragging, and whether you took it from the page itself instead of a list.
    var dragging: TabID?
    /// Something you carry is over the spaces' icons: their row keeps still under it.
    var overSpaces = false
    var draggedFromPage = false
    /// That drag as the system has it, which lets go of it once it's over, also when it never says so.
    @ObservationIgnored weak var dragSession: (any UIDragSession)?
    /// Who the system tells that it's over, kept until then: a tile or a list can go away in mid-drag.
    @ObservationIgnored var dragSource: AnyObject?
    var preview: URL? { didSet { if preview == nil { tellCameSoon() } } }
    var renaming: TabID?
    /// The step of the tour on screen; nil when it isn't running.
    var tour: TourStep.ID? { didSet { if tour == nil { tellCameSoon() } } }
    /// The app isn't on screen: the next time it is counts as opening it.
    @ObservationIgnored var away = true
    private(set) var toast: Toast?
    /// Where the swipe between spaces is, as a fraction of the space list (1.5 = halfway from the second to the third).
    var between: Double?
    /// The space a let-go swipe is sliding to, and which slide that is: a finger that comes back meanwhile lands it at once.
    @ObservationIgnored var landing: (space: Int, move: Int)?
    @ObservationIgnored var spaceMoves = 0
    /// Set by the layout: whether two pages fit side by side.
    var canSplit = false
    /// An open iPhone Duo held sideways, with its controls in the strip at the side: that brings a sidebar too.
    var controlsAtSide = false
    /// False where an iPhone Duo's clock floats over the page or stands in the strip at its side.
    @ObservationIgnored var clockHasBand = true { didSet { if clockHasBand != oldValue { pages.values.forEach { $0.colorAround() } } } }
    /// That sidebar comes from the controls' own side, so swipes on them move it.
    var sidebarAtControlsEdge: StageLayout.Edge?
    var sidebarAtControls: Bool { sidebarAtControlsEdge != nil }
    /// Whether a swipe that starts now on blank space in it is the sidebar's. While the spaces still slide it's for them.
    func blankMovesSidebar(next: Bool) -> Bool {
        guard let edge = sidebarAtControlsEdge else { return false }
        return (between == nil || config.mobile.blankSwipe == .sidebar) && config.mobile.blankMovesSidebar(next: next, edge: edge, here: state.activeSpace, count: state.spaces.count)
    }
    /// Where the sidebar is while it slides by itself, so that a finger can catch it there.
    @ObservationIgnored let sidebarSpot = SidebarSpot()
    /// Where a finger that comes down now finds it, from 0 to 1.
    var sidebarStart: CGFloat { sidebarPull == nil ? (sidebarShown ? 1 : 0) : min(1, max(0, sidebarSpot.at)) }

    @ObservationIgnored let store: Store
    @ObservationIgnored let engine = Engine()
    @ObservationIgnored private(set) var blocker: Blocker!
    @ObservationIgnored let vpn = VPN()
    @ObservationIgnored let downloads: Downloads
    /// Goes up with each link that opens behind the page, so that the tab count can show it.
    var tabsOpenedBehind = 0
    @ObservationIgnored let icons: IconStore
    @ObservationIgnored let pictures: PictureStore
    @ObservationIgnored private(set) var sync: SyncController!
    /// Agents on your computer that wait for you.
    @ObservationIgnored private(set) var agents: AgentDesk!
    /// Saved passwords.
    @ObservationIgnored private(set) var logins: LoginDesk!
    @ObservationIgnored private(set) var extensions: ExtensionDesk!
    @ObservationIgnored private var pages: [TabID: Page] = [:] {
        didSet { if pages.count != loadedTabs.count || !pages.keys.allSatisfy(loadedTabs.contains) { loadedTabs = Set(pages.keys) } }
    }
    /// The tabs in `pages`, for views that change as pages come and go.
    private var loadedTabs: Set<TabID> = []
    /// Goes up when pages are made again, so that the ones on screen come back.
    private(set) var remakes = 0
    /// Where those pages were.
    @ObservationIgnored private var kept: [TabID: Data] = [:]
    /// Pages in windows of their own, by numbers below zero.
    @ObservationIgnored var loose: [TabID: Page] = [:]
    /// The window with your tabs.
    var mainWindow: UUID?
    @ObservationIgnored weak var mainScene: UIWindowScene?
    /// Loaded tabs, the one used last at the end.
    @ObservationIgnored private var recent: [TabID] = []
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var toastEnds: Task<Void, Never>?
    @ObservationIgnored private var switched: (id: TabID, at: ContinuousClock.Instant, live: Bool)?

    public init(folder: URL, syncFolder: URL? = nil, githubClientID: String = "") {
        let store = Store(folder: folder)
        self.store = store
        downloads = Downloads(store: store)
        icons = IconStore(folder: folder.appending(path: "icons"))
        pictures = PictureStore(folder: folder.appending(path: "tabs"))
        downloads.browser = self
        extensions = ExtensionDesk(self)
        engine.news.browser = self
        readSaved()
        logins = LoginDesk(self)
        vpn.begin(self)
        sync = SyncController(browser: self, folder: syncFolder, githubClientID: githubClientID)
        agents = AgentDesk(self)
        if let id = activeTab { pictures.loadNow(id) }
        blocker = Blocker(store: store, settings: AdSettings(config, device))
        blocker.changed = { [weak self] in self?.eachPage { $0.setRules(for: $0.web.url?.host()) } }
        blocker.begin()
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.trimPages(to: 1) }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.store.waitsForUnlock else { return }
                self.readSaved()
                self.extensions.refresh()
                self.sync.connectIfPossible()
            }
        }
    }

    private func readSaved() {
        base = AppConfig(yaml: store.text("config.yaml") ?? "")
        edits = store.load(SpaceEdits.self, "spaces.json") ?? SpaceEdits()
        colors = store.load(SpaceColors.self, "colors.json") ?? SpaceColors()
        config = withEdits
        downloads.load()
        extensions.load()
        var s = store.load(BrowserState.self, "state.json") ?? BrowserState()
        s.recoverMail(from: store.load(Mail.self, "sent-tabs.json"))
        edits.syncs(with: s.syncedWith)
        history = store.load(History.self, "history.json") ?? History()
        devices = store.load([DeviceTabs].self, "devices.json") ?? []
        device = store.load(DeviceSettings.self, "device.json") ?? DeviceSettings()
        asks = store.load(Asks.self, "asks.json") ?? Asks()
        readingList = store.load(ReadingList.self, "reading.json") ?? ReadingList()
        s.reconcile(with: config)
        _ = s.archiveOldTabs(config: config)
        s.trackChanges()
        if config.mobile.opensInMobile, let i = s.spaces.firstIndex(where: { $0.kind == .mobile }) { s.activeSpace = i }
        state = s
        store.save(device, "device.json")
    }

    // MARK: looking things up

    var space: Space { state.spaces[state.activeSpace] }
    var activeTab: TabID? { space.active }
    var activePage: Page? { activeTab.flatMap { pages[$0] } }
    func isPrivate(_ id: TabID) -> Bool { state.spaces.contains { $0.kind == .private && $0.today.contains(id) } }

    func theme(at i: Int) -> Theme {
        guard state.spaces.indices.contains(i) else { return .midnight }
        let s = state.spaces[i]
        if let set = SpaceColors.setting(s), let picked = colors[set] { return config.theme(picked) }
        return switch s.kind {
        case .mobile: config.theme(config.mobile.spaceTheme)
        case .private: .privateTabs
        case .shared: config.theme(forSpace: s.name, at: config.spaces.firstIndex { $0.name == s.name } ?? i)
        }
    }

    func icon(at i: Int) -> String {
        guard state.spaces.indices.contains(i) else { return "" }
        let s = state.spaces[i]
        if let set = SpaceColors.setting(s, "icon"), case .named(let picked) = colors[set] { return picked }
        return switch s.kind {
        case .mobile: config.mobile.spaceIcon
        case .private: "◐"
        case .shared: config.spaces.first { $0.name == s.name }?.icon ?? ""
        }
    }

    /// The look on screen right now, part-way between two spaces during a swipe.
    var look: Theme {
        guard let b = between else { return theme(at: state.activeSpace) }
        let p = min(max(b, 0), Double(state.spaces.count - 1)), i = Int(p)
        return p == Double(i) ? theme(at: i) : theme(at: i).mixed(with: theme(at: i + 1), p - Double(i))
    }

    /// Liquid Glass in the space on screen; during a swipe, in the nearer one.
    var liquid: Bool {
        let i = min(max(Int((between ?? Double(state.activeSpace)).rounded()), 0), state.spaces.count - 1), s = state.spaces[i]
        return switch s.kind {
        case .mobile: config.mobile.spaceGlass ?? config.liquidGlass
        case .private: config.liquidGlass
        case .shared: config.liquidGlass(in: s.name)
        }
    }

    /// The tabs on screen: the active one, with its split partner when there's room for two.
    var visible: [TabID] {
        guard let id = activeTab else { return [] }
        return canSplit ? state.split(containing: id) ?? [id] : [id]
    }

    var sidebarShown: Bool { (config.mobile.sidebar != .never || controlsAtSide) && (device.sidebar[shape] ?? (config.mobile.sidebar == .shown)) }
    /// There's room for a sidebar and you want one.
    var hasSidebar: Bool { canSplit && (config.mobile.sidebar != .never || controlsAtSide) }

    /// Every tab of the space in the order you see them.
    var listed: [TabID] {
        let i = state.activeSpace
        return (space.kind == .shared ? state.shownFavorites : []) + state.tiles(in: i) + state.savedRows(in: i).filter { $0.folderOpen == nil }.map(\.id) + space.today
    }

    var searchEngine: String {
        if space.kind == .private, let own = [device.privateSearchEngine, config.mobile.privateSearchEngine].first(where: { $0.contains("%s") }) { return own }
        return device.searchEngine.contains("%s") ? device.searchEngine : config.forSpace(space.name).searchEngine
    }

    /// The built-in bangs, opened for the first "!" that you type.
    static let bangs = Bundle.module.url(forResource: "bangs", withExtension: "zip").flatMap { try? BangList(zip: Data(contentsOf: $0)) }

    /// The site that "Ask AI" asks, if you want one.
    var askAI: String { device.askAI ?? config.mobile.askAI }

    var fromOtherDevices: [(device: String, tab: SyncedTab)] {
        guard config.mobile.fromOtherDevices else { return [] }
        var seen = Set<String>()
        return devices.sorted { $0.updated > $1.updated }.flatMap { d in
            d.spaces.flatMap(\.tabs).filter { $0.url.hasPrefix("http") && seen.insert($0.url).inserted }.map { (d.device, $0) }
        }
    }

    // MARK: changing things

    /// Every change to tabs goes through here: it's saved shortly after and sent to your other devices.
    func edit(_ change: (inout BrowserState) -> Void) {
        var s = state
        change(&s)
        guard s != state else { return }
        s.trackChanges()
        state = s
        save()
        sync.changed()
        extensions.tabsChanged()
    }

    private func save() {
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { saveNow() }
        }
    }

    private func saveNow() {
        saving?.cancel()
        store.save(state.withoutPrivateTabs, "state.json")
        if state.mail != mailCopied, !store.waitsForUnlock {
            store.save(state.mail, "sent-tabs.json")
            mailCopied = state.mail
        }
        store.save(history, "history.json")
    }

    func applied(config yaml: String?, devices: [DeviceTabs], own: DeviceTabs?, from repo: String, locked: Bool) {
        var next = base
        if let yaml, yaml != store.text("config.yaml") {
            store.write(Data(yaml.utf8), "config.yaml")
            next = AppConfig(yaml: yaml)
        }
        var mine = edits
        mine.meet(repo, was: config, base: base, next: next, now: BrowserState.now())
        mine.hear(devices, me: device.id, now: BrowserState.now())
        edits = mine
        let isNew = next != base
        if isNew {
            base = next
            colors.settle(with: next)
        }
        useSettings()
        if isNew {
            // Turned off again later, it takes your yes again.
            if config.logins.needsFaceID { device.opensLoginsOn = nil }
            applyScripts()
            extensions.refresh()
            updateBlocking()
            eachPage { $0.setLook(for: $0.web.url?.host(), live: true) }
        }
        if devices != self.devices {
            self.devices = devices
            store.save(devices, "devices.json", backedUp: false)
        }
        // Without the key there's nothing to read yet, which isn't the same as nothing being there.
        guard !locked else { return }
        var s = state
        let gone = s.applyRemote(edits.follow(devices, me: device.id, base: base), own: own.map { edits.follow(own: $0, in: state) }, from: repo)
        if s != state {
            state = s
            save()
        }
        gone.forEach(forget)
    }

    /// Your other devices' tabs go with the connection; your own stay.
    func forgetDevices() {
        devices = []
        store.write(nil, "devices.json")
    }

    /// On disk before it goes up: the app may be stopped before the answer comes. Returns the file as computers know the spaces.
    func sending(_ file: DeviceTabs) -> DeviceTabs {
        state.sending(file)
        saveNow()
        var up = edits.asComputersKnow(file)
        if base.mobile.spaceEditing { edits.sending(edits.outgoing) } else { up.space_edits = nil }
        return up
    }

    func uploaded(_ file: DeviceTabs) {
        state.uploaded(file)
        save()
    }

    func forgetSync() {
        edits.forgetSync()
        guard state.syncedWith != nil else { return }
        state.forgetSync()
        save()
    }

    // MARK: your spaces

    private var withEdits: AppConfig {
        base.with(edits, mobileName: colors[SpaceColors.mobileName].flatMap { if case .named(let n) = $0 { n } else { nil } })
    }

    private func useSettings() {
        let next = withEdits
        guard next != config else { return }
        config = next
        autofill.refresh(self)
        withAnimation(Motion.move) { edit { $0.reconcile(with: next) } }
    }

    /// Whether a name can go to the space at `i`, or to a new one.
    func canName(_ name: String, at i: Int? = nil) -> Bool {
        let n = BrowserState.cleanName(name)
        return !n.isEmpty && !state.hasSpace(n, besides: i)
    }

    /// Makes a space with the sign-ins of the one you're in, and returns its place. Nil: it can't have that name.
    @discardableResult
    func addSpace(_ name: String) -> Int? {
        guard canName(name) else { return nil }
        let name = BrowserState.cleanName(name), from = space.kind == .private ? state.spaces.first { $0.kind == .shared } ?? space : space
        edits.add(name, profile: profile(of: from), now: BrowserState.now())
        useSettings()
        feel(.snap)
        sync.soon(after: 2)
        return state.sharedSpace(named: name)
    }

    /// False: it can't have that name.
    @discardableResult
    func renameSpace(_ i: Int, to name: String) -> Bool {
        guard state.spaces.indices.contains(i), state.spaces[i].kind != .private, canName(name, at: i) else { return false }
        let name = BrowserState.cleanName(name), old = state.spaces[i].name, now = BrowserState.now()
        guard name != old else { return true }
        edit { $0.renameSpace(i, to: name) }
        if state.spaces[i].kind == .mobile {
            colors.pick(.named(name), for: SpaceColors.mobileName, in: base, now: now)
        } else {
            edits.rename(old, to: name, in: config, now: now)
            colors.rename(old, to: name)
        }
        vpn.renamed(old, to: name)
        if coloring == old { coloring = name }
        useSettings()
        sync.soon(after: 2)
        return true
    }

    /// The Mobile space isn't removed here, and one shared space always stays.
    func canRemoveSpace(_ i: Int) -> Bool { state.canRemoveSpace(i) && (config.spaces.count > 1 || !config.hasSpace(state.spaces[i].name)) }

    func removeSpace(_ i: Int) {
        guard canRemoveSpace(i) else { return }
        let name = state.spaces[i].name, here = i == state.activeSpace, before = Set(state.tabs.keys)
        if here { leave() }
        withAnimation(Motion.move) { edit { $0.removeSpace(i) } }
        before.subtracting(state.tabs.keys).forEach(forget)
        edits.remove(name, now: BrowserState.now())
        colors.remove(name)
        vpn.renamed(name, to: nil)
        useSettings()
        feel(.heavy)
        if here { arrived() }
        sync.soon(after: 2)
    }

    @discardableResult
    func open(_ url: String, title: String = "", in space: Int? = nil, after: TabID? = nil, activate: Bool = true) -> TabID {
        var new = 0
        if activate { leave() }
        edit { new = $0.open(url, title: title, in: space ?? $0.activeSpace, after: after, onTop: config.newTabsOnTop, activate: activate) }
        if activate { arrived() } else { say("Opened in the background", action: ("Show", { [weak self] in self?.go(to: new) })) }
        feel(.snap)
        return new
    }

    /// What the command bar does with what you typed: in this tab, or a new one.
    func go(_ text: String, newTab: Bool) {
        let url = Routing.resolve(text, searchEngine: searchEngine)
        let routed = space.kind == .shared ? Routing.route(config.routes, url: url).flatMap { state.sharedSpace(named: $0) } : nil
        if !newTab, routed ?? state.activeSpace == state.activeSpace, let id = activeTab {
            page(id).load(url)
        } else {
            open(url, in: routed)
        }
    }

    func go(to id: TabID) {
        guard id != activeTab else { return }
        leave()
        edit { $0.activate(id) }
        arrived()
    }

    func go(toSpace i: Int) {
        guard state.spaces.indices.contains(i), i != state.activeSpace else { return }
        settleList()
        leave()
        edit { $0.activeSpace = i }
        feel(.snap)
        arrived()
    }

    /// The end of a swipe between spaces: the page already slid into place, so this only makes it official.
    func finishSwipe(to i: Int) {
        if i != state.activeSpace, state.spaces.indices.contains(i) {
            leave()
            edit { $0.activeSpace = i }
            arrived()
        }
        between = nil
    }

    /// The start page (or the Mobile launcher) of a space.
    func home() {
        guard activeTab != nil else { return }
        leave()
        edit { $0.spaces[$0.activeSpace].active = nil }
        vpn.look()
    }

    /// Keeps a picture of the page you're leaving, to show at once when you come back.
    /// The grid of tabs, with the page you're on as it looks now.
    func openGrid() {
        guard config.mobile.tabGrid, !gridOpen, sheet == nil, commandBar == nil else { return }
        for id in visible { if let p = pages[id] { keepPicture(of: p) } }
        showTabs(false)
        gridOpen = true
    }

    private func leave() {
        endWait()
        activePage?.barHidden = false
        for id in visible { if let p = pages[id] { keepPicture(of: p) } }
    }

    /// Asked for right away, because the page leaves the screen in this same moment.
    private func keepPicture(of p: Page) {
        let save = !isPrivate(p.id)
        p.picture { [pictures] image in if let image { pictures.keep(image, for: p.id, save: save) } }
    }

    private func arrived() {
        vpn.look()
        guard let id = activeTab else { return }
        switched = (id, .now, pages[id] != nil)
    }

    /// Called when a tab's first frame is up, to keep an eye on how long switching takes.
    func shown(_ id: TabID) {
        guard let s = switched, s.id == id else { return }
        switched = nil
        Log.line("speed", "tab switch \((ContinuousClock.now - s.at).milliseconds) ms (\(s.live ? "loaded" : "from its picture"))")
    }

    /// A saved tab only closes its page; taking it out of the list is `remove`. A page that closes itself does so quietly.
    func close(_ id: TabID, quietly: Bool = false) {
        if waiting == id { endWait() }
        let home = state.tabs[id]?.pinnedURL, goesHome = config.closedTabGoesHome
        let title = home.flatMap { h in history.entries.first { $0.url == h && !$0.title.isEmpty }?.title }
        edit { $0.close(id, goesHome: goesHome, homeTitle: title) }
        if state.tabs[id] == nil || goesHome { unload(id) } else { putAway(id) }
        if !quietly { feel(.snap) }
        endPrivateIfEmpty()
        arrived()
    }

    /// The list keeps its height until a second after this, or for as long as a finger is on a row.
    func holdList(resting: Bool = true) {
        closingTabs = true
        closingEnds?.cancel()
        closingEnds = resting ? Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.settleList() }
        } : nil
    }

    func settleList() {
        closingEnds?.cancel()
        if closingTabs { closingTabs = false }
    }

    /// Whether closing would do anything: a saved tab that rests at its own address is closed already.
    func canClose(_ id: TabID) -> Bool {
        guard state.isSaved(id), let t = state.tabs[id] else { return state.tabs[id] != nil }
        return loadedTabs.contains(id) || activeTab == id || t.pinnedURL.map { $0 != t.url } == true
    }

    /// Takes a saved tab, or a folder with its tabs, out of the list here and on your other devices.
    func remove(_ id: TabID) {
        let before = Set(state.tabs.keys), was = state.saved(id)
        edit { $0.remove(id) }
        let gone = before.subtracting(state.tabs.keys)
        gone.forEach(forget)
        feel(gone.count > 1 ? .heavy : .snap)
        arrived()
        if let was { sayNotSaved(was) }
    }

    private func sayNotSaved(_ was: BrowserState.Saved) {
        say("No longer saved, on any device", action: ("Undo", { [weak self] in withAnimation(Motion.move) { self?.edit { $0.putBack(was) } } }))
    }

    func clearToday(in i: Int) {
        let hidden = state.spaces[i].kind == .private
        var was: BrowserState.Cleared?
        edit { was = $0.clearToday(in: i) }
        guard let was, !was.tabs.isEmpty else { return endPrivateIfEmpty() }
        was.tabs.forEach { forget($0.id) }
        feel(.heavy)
        guard !hidden else { return endPrivateIfEmpty() }
        say("Closed \(was.tabs.count) tabs", action: ("Undo", { [weak self] in
            guard let self else { return }
            var next = state
            next.putBack(was)
            let moves = next.spaces[next.activeSpace].active != activeTab
            if moves { leave() }
            edit { $0.putBack(was) }
            if moves { arrived() }
        }))
    }

    func reopen(_ id: TabID? = nil) {
        leave()
        edit { $0.reopenClosed(id) }
        feel(.snap)
        arrived()
    }

    func move(_ id: TabID, to section: TabPlace, in space: Int? = nil) {
        move(id) { s in s.move(id, to: section, in: space ?? s.place(of: id)?.space ?? s.activeSpace) }
        feel(.snap)
    }

    /// Moves a tab or folder, and says so when that isn't all it did: a saved tab put in Today is no longer saved on any
    /// device, and one put in Mobile is a copy.
    func move(_ id: TabID, _ change: (inout BrowserState) -> Void) {
        let was = state.saved(id), count = state.tabs.count { $0.value.leaving == nil }
        edit(change)
        guard let was else { return }
        if !state.isSaved(id) {
            sayNotSaved(was)
        } else if state.tabs.count(where: { $0.value.leaving == nil }) > count {
            if was.section == .favorites { say("Copied. The original stays in your favorites") } else { say("Copied. The original stays in \(was.space)") }
        }
    }

    func startPrivate() {
        if let i = state.spaces.firstIndex(where: { $0.kind == .private }) { return go(toSpace: i) }
        leave()
        edit { s in
            s.spaces.append(Space(name: "Private", kind: .private))
            s.activeSpace = s.spaces.count - 1
        }
        feel(.snap)
    }

    /// Out of a locked private space, which stays as it is.
    func leavePrivate() { go(toSpace: state.spaces.firstIndex { $0.kind != .private } ?? 0) }

    func endPrivate() {
        feel(.heavy)
        dropPrivate()
    }

    private func dropPrivate() {
        guard let i = state.spaces.firstIndex(where: { $0.kind == .private }) else { return }
        let gone = state.spaces[i].today
        edit { s in
            gone.forEach { s.close($0) }
            s.spaces.remove(at: i)
            s.activeSpace = min(s.activeSpace, s.spaces.count - 1)
        }
        gone.forEach(forget)
        privateLocked = false
        engine.forgetPrivate()
        extensions.forgetPrivate()
        downloads.forgetPrivate()
    }

    private func endPrivateIfEmpty() {
        if let i = state.spaces.firstIndex(where: { $0.kind == .private }), state.spaces[i].today.isEmpty { dropPrivate() }
    }

    func openBeside(_ url: String, of id: TabID) {
        guard let place = state.place(of: id) else { return }
        edit { s in
            let new = s.open(url, in: place.space, after: id, activate: false)
            s.makeSplit(id, new)
            s.activate(id)
        }
        feel(.snap)
    }

    func split(with other: TabID) {
        guard let id = activeTab, id != other else { return }
        edit { $0.makeSplit(id, other) }
        showTabs(false)
    }

    // MARK: dragging and sliding

    /// A tab from a list (or from a page's handle) let go on one side of the page.
    func drop(_ id: TabID, leading: Bool) {
        guard state.tabs[id] != nil else { return }
        guard activeTab != nil else { return openHere(id) }
        leave()
        withAnimation(Motion.move) { edit { $0.place(id, leading: leading) } }
        showTabs(false)
        feel(.drop)
        arrived()
    }

    /// Dropped where a space shows no page: the tab opens in that space, not in the one it came from.
    func openHere(_ id: TabID) {
        guard state.tabs[id] != nil else { return }
        leave()
        withAnimation(Motion.move) {
            edit { s in
                let here = s.bring(id)
                s.activate(here)
            }
        }
        showTabs(false)
        feel(.drop)
        arrived()
    }

    func endSplit(_ id: TabID, showing other: TabID? = nil) {
        guard state.split(containing: id) != nil else { return }
        leave()
        withAnimation(Motion.move) {
            edit { s in
                s.endSplit(id)
                if let other { s.activate(other) }
            }
        }
        device.splitShare = 0.5
        arrived()
    }

    /// A link or words dropped in from a page or another app.
    func take(_ items: [NSItemProvider], then use: @escaping @MainActor (String) -> Void) {
        for p in items {
            let wanted: NSItemProviderReading.Type = p.canLoadObject(ofClass: NSURL.self) ? NSURL.self : NSString.self
            guard p.canLoadObject(ofClass: wanted) else { continue }
            _ = p.loadObject(ofClass: wanted) { [weak self] object, _ in
                let text = (object as? NSURL)?.absoluteString ?? (object as? NSString) as String? ?? ""
                Task { @MainActor [weak self] in
                    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let self, !t.isEmpty else { return }
                    use(Routing.resolve(String(t.prefix(2000)), searchEngine: self.searchEngine))
                }
            }
        }
    }

    func showTabs(_ open: Bool, speed: CGFloat = 0) {
        guard drawerOpen != open || drawerPull != nil else { return }
        settleList()
        let pulled = drawerPull, left = (open ? drawerExtent : 0) - (pulled ?? (drawerOpen ? drawerExtent : 0)), began = ContinuousClock.now
        withAnimation(Motion.slide(over: left, speed: speed), completionCriteria: .removed) { (drawerOpen, drawerPull) = (open, nil) } completion: { [self] in
            listsStopped += 1
            if pulled != nil { Log.line("speed", "tab list \(open ? "in" : "away") \((ContinuousClock.now - began).milliseconds) ms after the finger let go, \(Int(abs(left))) points at \(Int(speed)) pt/s") }
        }
    }

    /// In the first space nothing comes before it, and in the last nothing after: a swipe that way puts the tab list away instead. Not
    /// when the list would have to leave against your finger.
    func leavesList(next: Bool) -> Bool {
        guard drawerOpen, config.mobile.endSwipeCloses, state.activeSpace == (next ? state.spaces.count - 1 : 0) else { return false }
        return switch drawerEdge {
        case .bottom: true
        case .trailing: !next
        case .leading: next
        }
    }

    /// A sheet at the bottom goes down a little faster than the finger goes sideways: it's taller than a thumb's swipe.
    private var awayStep: CGFloat { drawerEdge == .bottom ? 1.3 : 1 }
    func pullListAway(_ d: CGFloat) { drawerPull = drawerExtent - max(0, d) * awayStep }
    func releaseListAway(speed: CGFloat) { releaseDrawer(speed: -speed * awayStep) }

    /// The finger let go of the sheet: where it was heading decides, so a flick and a slow pull both do what you meant.
    func releaseDrawer(speed: CGFloat) {
        guard let pull = drawerPull else { return }
        let open = StageLayout.opens(at: pull, speed: speed, of: drawerExtent)
        if drawerSwipe.ended(acts: open != drawerOpen) { feel(.threshold) }
        showTabs(open, speed: speed)
    }

    /// Slides the sidebar the rest of the way. The page keeps its full width until the end, so it lays out once.
    /// `speed` is the finger's, in widths of the sidebar a second.
    func slideSidebar(to shown: Bool, speed: CGFloat = 0, quiet: Bool = false) {
        sidebarMove += 1
        SlideMeter.moves(sidebarSpot)
        SlideMeter.note("goes \(shown ? "in" : "out") at \(speed)")
        let move = sidebarMove
        let rested = sidebarPull == nil
        if rested { (sidebarPull, sidebarSpot.at) = (sidebarShown ? 1 : 0, sidebarShown ? 1 : 0) } else if sidebarSwipe.ended(acts: shown != sidebarShown), !quiet { feel(.threshold) }
        device.sidebar[shape] = shown
        if shown { barPulls = false }
        // In hundredths, as `slide` counts in points.
        let left = ((shown ? 1 : 0) - (sidebarPull ?? 0)) * 100
        func go() {
            withAnimation(UIAccessibility.isReduceMotionEnabled ? Motion.fade : Motion.slide(over: left, speed: speed * 100)) { sidebarPull = shown ? 1 : 0 } completion: { [self] in
                if move == sidebarMove { (sidebarPull, barPulls) = (nil, false); SlideMeter.rests() }
                listsStopped += 1
            }
        }
        // From rest, its new layout comes first and then it moves. A finger that lets go has that already, and nothing may stand still then.
        if rested { Task { go() } } else { go() }
    }

    /// The clock goes away with the bar while you scroll, and takes its room at the top of the page with it.
    @ObservationIgnored var clockHides = false
    /// A finger on the bar at the bottom is bringing the sidebar.
    var barPulls = false
    /// Where there's a sidebar, it's the only tab list, unless you want the sheet as well.
    var listIsSidebar: Bool { hasSidebar && !config.mobile.hiddenSidebarOpensSheet }

    /// Brings the tab list this shape has, or puts it away.
    func showList(_ open: Bool) {
        guard listIsSidebar else { return showTabs(open) }
        guard open != sidebarShown else { return }
        feel(.snap)
        slideSidebar(to: open)
    }

    func toggleSidebar() {
        let was = sidebarShown
        showTabs(false)
        feel(.snap)
        slideSidebar(to: !was)
        tapped { $0.slideSidebar(to: was, quiet: true) }
    }

    /// The tab count's tap.
    func toggleList() {
        let sidebar = listIsSidebar, was = sidebar ? sidebarShown : drawerOpen
        showList(!was)
        tapped { sidebar ? $0.slideSidebar(to: was, quiet: true) : $0.showTabs(was) }
    }

    /// The address's tap.
    func askAddress() {
        commandBar = activeTab == nil ? .newTab : .thisTab
        tapped { _ in }
    }

    /// `shows`: letting go here would leave it out. Nil: when more than half of it is.
    func pullSidebar(_ fraction: CGFloat, shows: Bool? = nil) {
        sidebarMove += 1
        SlideMeter.moves(sidebarSpot)
        SlideMeter.note("finger \(fraction)")
        (sidebarPull, sidebarSpot.at) = (fraction, fraction)
        if sidebarSwipe.moved(past: (shows ?? (fraction > 0.5)) != sidebarShown) { feel(.threshold) }
    }

    /// A finger moved the spaces `by` of one: a tick at `point`, where letting go changes space, and a bump where there are no more.
    func feelSpaces(_ by: Double, point: Double) {
        let more = state.spaces.indices.contains(state.activeSpace + (by > 0 ? 1 : -1))
        if spaceSwipe.moved(past: more && abs(by) > point) { feel(.threshold) }
        if spaceEnd.moved(past: !more && abs(by) > 0.08) { feel(.edge) }
    }

    /// The finger let go of the spaces, and they go on to another one, or would if there were more.
    func feelSpacesEnd(goes: Bool, changes: Bool) {
        if spaceSwipe.ended(acts: changes) { feel(.threshold) }
        if spaceEnd.ended(acts: goes && !changes) { feel(.edge) }
    }

    // MARK: keyboard shortcuts

    func run(_ c: Shortcut.Command) {
        let list = listed, here = activeTab.flatMap { list.firstIndex(of: $0) }
        func step(_ by: Int) {
            guard !list.isEmpty else { return }
            go(to: list[here.map { ($0 + by + list.count) % list.count } ?? 0])
        }
        switch c {
        case .search, .newTab: commandBar = .newTab
        case .address: askAddress()
        case .closeTab: if let id = activeTab { close(id) }
        case .reopenTab: reopen()
        case .privateTab: startPrivate(); commandBar = .newTab
        case .copyLink: if let id = activeTab, let t = state.tabs[id] { copy(t.url) }
        case .sidebar: if hasSidebar { toggleSidebar() } else { showTabs(!drawerOpen) }
        case .pin:
            if let id = activeTab, !isPrivate(id), let p = state.place(of: id) { move(id, to: p.section == .pinned ? .today : .pinned) }
        case .reload: activePage?.reload()
        case .back: activePage?.stepBack()
        case .forward: activePage?.web.goForward()
        case .find: activePage?.find()
        case .sync: Task { await sync.runByHand() }
        case .settings: sheet = .settings
        case .downloads: sheet = .downloads
        case .nextTab: step(1)
        case .previousTab: step(-1)
        case .nextSpace: go(toSpace: (state.activeSpace + 1) % state.spaces.count)
        case .previousSpace: go(toSpace: (state.activeSpace + state.spaces.count - 1) % state.spaces.count)
        case .endSplit: if let id = activeTab { endSplit(id, showing: id) }
        case .space(let i): go(toSpace: i)
        case .tab(let i): if list.indices.contains(i) { go(to: list[i]) }
        case .lastTab: if let id = list.last { go(to: id) }
        case .home: home()
        case .savePage: savePage()
        case .share: activePage?.share()
        case .desktopSite: if let id = activeTab { setDesktopSite(!isDesktop(id), for: id) }
        case .scan: sheet = .scanner
        case .speak: sheet = .voice
        case .clearToday: clearToday(in: state.activeSpace)
        case .scrollTop: activePage?.scroll(toTop: true)
        case .scrollBottom: activePage?.scroll(toTop: false)
        case .customize: customize()
        case .filterPage: filterPage()
        case .compareTabs: compareTabs()
        case .pageTools: if activePage != nil, !pageTools.isEmpty { sheet = .pageTools }
        case .reader: openReader()
        case .readLater: readLater()
        case .readingList: sheet = .readingList
        case .translate: translatePage()
        case .darkPage: if let site = activePage?.site { setDark(!wantsDark(site)) }
        case .printPage: printPage()
        case .savePDF: savePDF()
        case .hideOnPage: if pageTools.contains(.hideElement) || space.kind != .private { hideOnPage() } else { say("Private tabs don’t keep what you hide") }
        case .miniPlayer: miniPlayer()
        case .copyMarkdown: copyMarkdown()
        case .tabGrid: openGrid()
        case .biggerText: resizeText(1)
        case .smallerText: resizeText(-1)
        case .normalText: resizeText(0)
        case .adBlocking: if let host = activePage?.web.url?.host() { setBlocking(!blocksAds(on: host)) }
        case .history: sheet = .history
        case .askPage: askPage()
        case .sendTab: sendTab()
        case .passwords: if config.logins.enabled { sheet = .passwords }
        case .report: reportBug()
        case .extensions:
            if extensions.works { sheet = .extensions } else { say(ExtensionDesk.hasEngine ? "Extensions are off in your settings" : "Extensions need iOS 18.4 or later") }
        }
    }

    // MARK: pages

    func eachPage(_ change: (Page) -> Void) { (Array(pages.values) + loose.values).forEach(change) }

    /// What Page Tools offers for this page, in your order.
    var pageTools: [MobileConfig.PageTool] {
        let hidden = space.kind == .private, file = activePage?.isFile == true
        return config.mobile.pageTools.filter { t in
            switch t {
            case .reader, .translate, .darkPage, .miniPlayer, .copyMarkdown: !file
            // Private tabs leave nothing behind, and this would.
            case .hideElement: !file && !hidden
            case .readLater: config.mobile.readingList && !hidden
            case .askPage: canAskPage && !file
            case .sendTab: canSendTab && !hidden
            case .extensions: extensions.anyOn
            default: true
            }
        }
    }

    /// After the settings or your OK to them changed.
    func applyScripts() { eachPage { $0.setScripts() } }

    /// After a change to the settings or to this phone's own lists. Nil until the app has started.
    private func updateBlocking() { blocker?.update(AdSettings(config, device)) }

    /// The loaded page for a tab, made (and filled from its saved state) if it isn't there.
    func page(_ id: TabID) -> Page {
        if let p = pages[id] {
            if recent.last != id {
                recent.removeAll { $0 == id }
                recent.append(id)
            }
            return p
        }
        let began = ContinuousClock.now
        let space = state.place(of: id).map { state.spaces[$0.space] } ?? self.space
        let hidden = space.kind == .private, profile = self.profile(of: space), data = hidden ? engine.privateDataStore() : engine.store(profile: profile)
        let p = Page(id: id, web: PageWebView(frame: .zero, configuration: engine.configuration(store: data, passkeys: offersPasskeys, extensions: extensions.controller(profile: hidden ? nil : profile))), profile: profile, browser: self)
        add(p)
        let file = store, was = kept.removeValue(forKey: id)
        p.start(state.tabs[id]?.url ?? "about:blank") { was ?? file.data("tabs/\(id).state") }
        Log.line("speed", "made a page in \((ContinuousClock.now - began).milliseconds) ms")
        return p
    }

    func profile(of s: Space) -> String { config.profile(of: s) }

    /// A tab's page, or a window's, if it's loaded.
    func loaded(_ id: TabID) -> Page? { id < 0 ? loose[id] : pages[id] }

    /// Makes these pages again, each where it was: a web view can't take on extensions later. One that plays or downloads is left alone.
    func remake(_ which: @escaping (Page) -> Bool) {
        let some = pages.values.filter { which($0) && !downloads.uses($0.web) }
        guard !some.isEmpty else { return }
        Task {
            for p in some {
                // Half loaded, it would come back as an empty page.
                for _ in 0..<75 where p.loading { try? await Task.sleep(for: .milliseconds(200)) }
                if await p.web.requestMediaPlaybackState() == .playing { continue }
                guard pages[p.id] === p else { continue }
                if p.problem == nil, p.web.url != nil { kept[p.id] = p.web.interactionState as? Data }
                p.save()
                pages[p.id] = nil
                recent.removeAll { $0 == p.id }
            }
            remakes += 1
        }
    }

    private func add(_ p: Page) {
        pages[p.id] = p
        recent.removeAll { $0 == p.id }
        recent.append(p.id)
        if waiting != p.id { trimSoon() }
    }

    private func trimSoon() { Task { trimPages(to: config.mobile.liveTabs) } }

    /// Starts the page of the tab you just tapped, at the size it will have. Until it's shown, nothing else hears of it.
    func loadWaiting() {
        guard let id = waiting, pages[id] == nil else { return }
        let size = activePage?.web.bounds.size ?? .zero
        wait?.fresh = true
        page(id).web.frame.size = size.width > 0 ? size : UIScreen.main.bounds.size
    }

    /// That page is on screen now, and counts as any other.
    func settle(_ id: TabID) {
        pages[id]?.report()
        trimSoon()
    }

    /// Takes a page away as if it had never been there: what was kept of the tab before stays.
    func drop(_ id: TabID) {
        pages[id]?.web.stopLoading()
        pages[id] = nil
        recent.removeAll { $0 == id }
    }

    /// Puts away the pages used longest ago, except what's on screen or playing.
    private func trimPages(to count: Int) {
        let onScreen = Set(visible)
        var extra = pages.count - max(count, onScreen.count)
        Task {
            for id in recent where extra > 0 && !onScreen.contains(id) {
                guard let p = pages[id], !downloads.uses(p.web) else { continue }
                if await p.web.requestMediaPlaybackState() == .playing { continue }
                if config.mobile.keepsForms, await !p.web.ask("return globalThis.__valerie ? __valerie.halfFilled() : []").isEmpty { continue }
                // You may have come back to it, or closed it, in the meantime.
                guard pages[id] === p, !visible.contains(id) else { continue }
                putAway(id)
                extra -= 1
            }
        }
    }

    func putAway(_ id: TabID) {
        guard let p = pages[id], !visible.contains(id) else { return }
        p.save()
        pages[id] = nil
        recent.removeAll { $0 == id }
    }

    private func forget(_ id: TabID) {
        if state.tabs[id] == nil { unload(id) }
    }

    /// Drops the page and what was kept of it, so the tab starts fresh the next time.
    private func unload(_ id: TabID) {
        pages[id]?.web.stopLoading()
        pages[id] = nil
        recent.removeAll { $0 == id }
        store.write(nil, "tabs/\(id).state")
        pictures.drop(id)
        kept[id] = nil
    }

    func openWindow(from opener: TabID, configuration: WKWebViewConfiguration, url: String) -> WKWebView {
        leave()
        // It arrives with its opener's own controller, and what's blocked or scripted on one page mustn't change the other.
        configuration.userContentController = Engine.controller(passkeys: offersPasskeys)
        var new = 0
        edit { s in new = s.open(url, in: s.place(of: opener)?.space ?? s.activeSpace, after: opener) }
        let p = Page(id: new, web: PageWebView(frame: .zero, configuration: configuration), profile: loaded(opener)?.profile ?? profile(of: space), browser: self)
        p.opener = opener
        add(p)
        return p.web
    }

    /// A download goes on after its tab closes, and a tab that was only opened to download closes itself.
    func began(_ d: WKDownload, on p: Page) {
        downloads.begin(d, web: p.web, profile: p.web.configuration.websiteDataStore.isPersistent ? p.profile : nil)
        let shown = p.web.backForwardList.currentItem?.url.absoluteString ?? "about:blank"
        if shown == "about:blank", !p.canGoBack, state.tabs[p.id] != nil { close(p.id, quietly: true) }
    }

    /// Saves downloads to this folder, as if you had chosen it.
    public func saveDownloads(to folder: URL) { Task { await downloads.use(folder) } }

    /// Gives what's still on its way the time that the system leaves the app.
    public func finishDownloads() async { await downloads.finish() }

    func pageChanged(_ id: TabID, url: String, title: String) {
        if id < 0 { return history.visit(url, title: title) }
        guard pages[id] != nil, wait?.id != id || wait?.fresh != true, let t = state.tabs[id], t.url != url || (!title.isEmpty && t.title != title) else { return }
        edit { s in
            if s.tabs[id]?.url != url, title.isEmpty { s.tabs[id]?.title = "" }
            s.tabs[id]?.url = url
            if !title.isEmpty { s.tabs[id]?.title = title }
        }
        if !isPrivate(id) { history.visit(url, title: title) }
        if visible.contains(id) { vpn.look() }
    }

    func pageFinished(_ p: Page) {
        guard let url = p.web.url?.absoluteString else { return }
        let hidden = isPrivate(p.id)
        Task {
            await icons.learn(from: p.web, url: url, save: !hidden)
            if visible.contains(p.id) { keepPicture(of: p) }
        }
    }

    func setDesktopSite(_ on: Bool, for id: TabID) {
        let already = opensDesktop
        edit {
            $0.tabs[id]?.desktopSite = on && !already
            $0.tabs[id]?.mobileSite = already && !on ? true : nil
        }
        pages[id]?.setAgent()
        pages[id]?.reload()
    }

    // MARK: the app's life

    /// For test runs that start past the first-launch screens.
    public func skipWelcome() { device.welcomed = true }

    /// Tabs a test run starts with: the first is at the top of Today and on screen.
    public func openForTests(_ urls: [String], in space: String? = nil) {
        edit { s in
            if let i = s.spaces.firstIndex(where: { $0.name == space }) { s.activeSpace = i }
            for u in urls.reversed() { s.open(u, in: s.activeSpace) }
        }
    }

    public func becameActive() {
        cameOnScreen()
        vpn.cameBack()
        endLostDrag()
        // Before anything old is archived.
        tellCame()
        countUse()
        tellNews()
        var gone: [TabID] = []
        edit { s in
            if let id = s.spaces[s.activeSpace].active { s.tabs[id]?.lastActive = BrowserState.now() }
            gone = s.archiveOldTabs(config: config)
        }
        gone.forEach(forget)
        store.dropPages(keeping: Set(state.tabs.keys))
        sync.soon(after: 0.3)
        agents.cameBack()
        takeShared()
        blocker.check()
        autofill.refresh(self)
    }

    /// Everything on disk before the system may stop the app.
    public func willLeave() async {
        vpn.left()
        pages.values.forEach { $0.save() }
        saveEverything()
        for id in visible {
            guard let p = pages[id] else { continue }
            let image = await withCheckedContinuation { done in p.picture { done.resume(returning: $0) } }
            if let image { pictures.keep(image, for: id, save: !isPrivate(id)) }
        }
        saveEverything()
    }

    /// Doesn't return before it's all on disk.
    public func saveEverything() {
        saveNow()
        store.flush()
    }

    /// The background refresh: one sync, without touching the screen.
    public func syncInBackground() async {
        await sync.run()
        saveEverything()
    }

    /// Pages you visited in another browser. Returns how many are new here.
    func addHistory(_ more: [HistoryEntry]) -> Int {
        let known = Set(history.entries.map(\.url))
        history.add(more)
        save()
        return history.entries.count { !known.contains($0.url) }
    }

    /// A website as if you had never been there: visits, cookies, sign-ins, choices and open pages. Saved tabs and passwords stay.
    func forgetWebsite(_ site: String) async {
        let tabs = state.tabs.filter { Routing.site($0.value.url, isOf: site) && !isPrivate($0.key) }.map(\.key)
        for id in tabs { if state.isSaved(id) { if canClose(id) { close(id, quietly: true) }; unload(id) } else { close(id, quietly: true) } }
        edit { $0.closed.removeAll { Routing.site($0.tab.url, isOf: site) } }
        history.forget(site: site)
        for host in device.sites.keys where host == site || host.hasSuffix("." + site) { device.sites[host] = nil }
        saveNow()
        await engine.forget(site: site)
        feel(.done)
        say("\(site) is forgotten")
    }

    func forgetVisit(_ url: String) {
        history.remove(url)
        save()
    }

    /// What you visited since then, and what websites kept in that time.
    func clear(since: Date) async {
        history.clear(since: Int(since.timeIntervalSince1970))
        saveNow()
        await engine.clearWebsiteData(since: since)
        feel(.done)
        say("History and website data cleared")
    }

    func clearEverything() async {
        dropPrivate()
        pages.removeAll()
        kept.removeAll()
        recent.removeAll()
        edit { s in
            s.closed = []
            for i in s.spaces.indices { s.spaces[i].active = nil }
        }
        history.clear()
        downloads.clearList()
        saveNow()
        store.dropPages(keeping: [])
        pictures.clear()
        icons.clear()
        await engine.clearWebsiteData()
        feel(.done)
        say("History and website data cleared")
    }

    // MARK: small things

    func copy(_ text: String) {
        UIPasteboard.general.string = text
        feel(.snap)
        say("Copied")
    }

    /// Seconds that a message with a button stays. Tests on iOS 27 need it longer.
    @ObservationIgnored public var undoStays = 4.5

    /// A message in Valerie's own words, which a literal is: those are in the catalog of translations.
    func say(_ text: LocalizedStringResource, action: (label: LocalizedStringResource, run: () -> Void)? = nil, stays: Double? = nil) { say(ready: String(localized: text), action, stays) }
    /// Words that are finished already, such as an answer from a computer.
    @_disfavoredOverload func say(_ text: String, action: (label: LocalizedStringResource, run: () -> Void)? = nil) { say(ready: text, action) }

    private func say(ready text: String, _ action: (label: LocalizedStringResource, run: () -> Void)?, _ stays: Double? = nil) {
        toast = Toast(text: text, label: action.map { String(localized: $0.label) }) { [weak self] in
            // The key stays English in every language.
            if action?.label.key == "Undo" { self?.feel(.snap) }
            action?.run()
        }
        UIAccessibility.post(notification: .announcement, argument: text)
        toastEnds?.cancel()
        toastEnds = Task {
            try? await Task.sleep(for: .seconds(max(stays ?? 0, action == nil ? 2.2 : undoStays)))
            if !Task.isCancelled { dismissToast() }
        }
    }

    func dismissToast() {
        toast = nil
        tellCameSoon()
    }
}

enum CommandBarMode: Equatable { case thisTab, newTab }

extension Duration {
    var milliseconds: Int { Int(components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000) }
}
#endif
