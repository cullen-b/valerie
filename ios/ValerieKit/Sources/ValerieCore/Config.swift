import Foundation

public enum ThemeRef: Sendable, Equatable {
    case named(String)
    case inline(Theme)
}

public struct SpaceConfig: Sendable, Equatable {
    public var name: String
    public var profile: String?
    public var theme: ThemeRef?
    public var icon: String?
    var settings: YAMLValue = .null
}

public struct Route: Sendable, Equatable {
    public var pattern: String
    public var space: String
    public init(pattern: String, space: String) { (self.pattern, self.space) = (pattern, space) }
}

/// The `mobile:` section: settings the phone reads and the desktop ignores.
public struct MobileConfig: Sendable, Equatable {
    public enum Position: String, Sendable { case first, last }
    public enum Side: String, Sendable { case right, left }
    /// Where a sideways swipe changes space: the controls always, then the tab list's blank space, then the rest of it but its tabs, and start pages.
    public enum SpaceSwipe: String, Sendable { case controls, blank = "blank_space", anywhere }
    /// What a finger comes down on in the tab list.
    public enum ListPart: CaseIterable, Sendable { case blank, folder, newTab, tab, tile }

    /// Whether a sideways swipe that starts there changes space. Never on a tab, which has its own swipes, or a tile.
    public func changesSpace(_ part: ListPart) -> Bool {
        switch part {
        case .blank: spaceSwipe != .controls
        case .folder: spaceSwipe != .controls && swipesOnFolders
        case .newTab: spaceSwipe == .anywhere
        case .tab, .tile: false
        }
    }
    public enum Bar: String, Sendable { case auto, beside, bottom }
    /// Whether a big screen has a sidebar, and how it starts. Never: the tab list comes up from the bar there too.
    public enum Sidebar: String, Sendable { case never, shown, hidden }
    /// A start from scratch shows the Mobile space, not the space you left.
    public var opensInMobile = true
    public var edgeToEdge = true
    public var spaceEnabled = true
    public var spaceName = "Mobile"
    public var spaceIcon = "●"
    public var spaceTheme: ThemeRef? = .named("rose")
    /// Nil: as in the other spaces.
    public var spaceGlass: Bool?
    public var spacePosition = Position.first
    public var spaceArchiveAfterHours = 6.0
    public var spaceSites: [String] = []
    public var spaceButtons = false
    public var bar = Bar.bottom
    public var hideBarOnScroll = true
    public var stripSearchButton = false
    public var saveButton = true
    public var reloadButton = true
    /// Back keeps its place in the bar when there's nothing to go back to.
    public var backAlways = true
    public var spaceButton = false
    /// On a closed iPhone Duo, whose controls are at the side, the tab list comes up from the bottom all the same.
    public var tabListFromBottom = true
    public var pullDownCloses = true
    public var spaceSwipe = SpaceSwipe.blank
    public var swipesOnFolders = true
    /// A tab carried to the side of the list and held there goes on to the next space.
    public var dragChangesSpace = true
    public var tabCloseButtons = true
    /// Every tab as a picture of its page: pinch a page small, or hold the tab count.
    public var tabGrid = true
    /// A page where you began to fill in a form stays loaded, however many others you open.
    public var keepsForms = true
    public var savedTabMinus = true
    /// The words on the line above today's tabs.
    public var todayLabels = false
    /// How many spaces' icons show at once under the tabs; 0 is all of them.
    public var spaceIcons = 3
    /// The small grip on the inner edge of the sidebar, and of the tab list when it comes from the side.
    public var sideGrip = false
    /// What changes space on the spaces' icons in an iPhone Duo's strip. Auto: sideways, unless that brings a sidebar.
    public enum StripSwipe: String, Sendable { case auto, sideways, upDown = "up_down" }
    public var stripSwipe = StripSwipe.auto
    public func iconsSwipeSideways(besideSidebar: Bool) -> Bool { stripSwipe == .auto ? !besideSidebar : stripSwipe == .sideways }
    /// In the first or the last space, a swipe towards the side with no space puts the tab list away.
    public var endSwipeCloses = true
    public var privateButton = false
    public var swipeCloses = true
    public var swipeKeeps = true
    /// Seconds from the touch until a tab held still opens its menu; 0 only when you let go.
    public var tabMenuAfter = 1.2
    /// What two quick taps on a link do, and one tap with two fingers.
    public enum LinkTap: String, Sendable {
        case backgroundTab = "background_tab", newTab = "new_tab", off
        // YAML reads a bare `off` as false.
        init?(_ y: YAMLValue) {
            guard let tap = y.bool.map({ $0 ? .backgroundTab : .off }) ?? y.string.flatMap({ LinkTap(rawValue: $0) }) else { return nil }
            self = tap
        }
    }
    public var doubleTapLink = LinkTap.backgroundTab
    public var twoFingerTapLink = LinkTap.backgroundTab
    /// What two quick taps do where there's nothing to press.
    public enum PageTap: String, Sendable {
        case commandBar = "command_bar", zoom, off
        init?(_ y: YAMLValue) {
            guard let tap = y.bool.map({ $0 ? .commandBar : .off }) ?? y.string.flatMap({ PageTap(rawValue: $0) }) else { return nil }
            self = tap
        }
    }
    public var doubleTapPage = PageTap.commandBar
    /// A swipe anywhere on a page goes back and forward, not only one from the edge.
    public var swipesAnywhere = true
    /// Two quick taps on a blank part of the list, the sidebar button, the tab count or the address open the command bar.
    public var doubleTapSearches = true
    /// What two quick taps on a tab do. Closing is for saved ones: the page goes, the tab stays.
    public enum TabTap: String, Sendable {
        case close, menu, off
        // YAML reads a bare `off` as false.
        init?(_ y: YAMLValue) {
            guard let tap = y.bool == false ? .off : y.string.flatMap({ TabTap(rawValue: $0) }) else { return nil }
            self = tap
        }
    }
    public var doubleTapSavedTab = TabTap.menu
    public var doubleTapTab = TabTap.menu
    /// Seconds from the first tap on a tab in which a second one counts, before the tab opens.
    public var doubleTapWait = 0.3
    /// What you look for from a saved tab's address opens in a new tab, and the saved one stays on its page.
    public var savedAddressOpensTab = true
    public var haptics = HapticLevel.full
    public var liveTabs = 4
    /// From the bar to the bottom edge of an upright screen, clear of the system's swipe that leaves the app.
    public var barGap = 36.0
    /// Files go to the Downloads folder, which you choose once, and not to Valerie's own.
    public var downloadsFolder = true
    public var downloadsMenu = true
    public var fromOtherDevices = true
    public var agentsAtWork = true
    public var searchSuggestions = true
    /// The field is right above the keyboard on every screen, not at the top of its panel on big ones.
    public var searchFieldLow = true
    public var searchTopHit = true
    public var searchSavedFirst = true
    public var searchButtons = true
    public var searchCloseButton = true
    /// The site of `site_search` that "Ask AI" asks; empty = no such row.
    public var askAI = "ChatGPT"
    /// A search address for private tabs; empty = the usual one.
    public var privateSearchEngine = ""
    public var searchOpensKeyboard = false
    public var sidebar = Sidebar.never
    public var sidebarSide = Side.right
    /// The bar mirrored, and the sidebar at the left.
    public var leftHanded = false
    /// On an open iPhone Duo, sites load as they do on a computer.
    public var unfoldedDesktop = true
    /// The reader shows two pages next to each other where the screen is wide.
    public var readerBook = true
    /// The page's corners where it meets the sidebar.
    public var sidebarCornerRadius = 24.0
    public var sidebarSpaceName = false
    public var fillTileRows = true
    public var sidebarSaveButton = false
    /// While the sidebar is hidden, the controls at the bottom bring the sheet instead of the sidebar.
    public var hiddenSidebarOpensSheet = false
    /// An open iPhone Duo held sideways has its controls in the strip with the clock, and a sidebar next to them.
    public var unfoldedAtTheSide = true
    /// On a closed iPhone Duo pages have the whole screen, and the clock floats over them.
    public var foldedFullScreen = true
    /// The same on an open one with the clock in the top row.
    public var unfoldedFullScreen = true
    /// What a sideways swipe on blank space does in the sidebar next to the controls of an open iPhone Duo. Both: it changes space, and in the space
    /// at the end, towards the side with no more spaces, it puts the sidebar away.
    public enum BlankSwipe: String, Sendable { case both, sidebar, space }
    public var blankSwipe = BlankSwipe.both
    /// Whether such a swipe is the sidebar's, in space `here` of `count`. `next`: that way lies the next space, not the one before. The sidebar only
    /// leaves with the finger, so at the trailing edge that's in the first space, and at the leading edge in the last.
    public func blankMovesSidebar(next: Bool, edge: StageLayout.Edge, here: Int, count: Int) -> Bool {
        switch blankSwipe {
        case .both: endSwipeCloses && next == (edge == .leading) && here == (next ? count - 1 : 0)
        case .sidebar: true
        case .space: false
        }
    }
    /// Behind that clock: glass in the page's colour, in the theme's, or none.
    public enum ClockGlass: String, Sendable { case page, theme, off }
    public var clockGlass = ClockGlass.page
    /// That clock goes while it covers a button of the page.
    public var clockHidesForButtons = true
    /// On an open iPhone Duo.
    public var clockInSidebar = true
    public var tour = true
    /// After the first setup only the steps that you do yourself.
    public var firstTourShort = true
    /// Which steps the first setup has, and whether it ends in the search field.
    public var setupCleanPage = true
    public var setupBookmarks = true
    public var setupSync = true
    public var setupEndsInSearch = true
    /// Ask while setting up whether agents may notify you.
    public var askNotifications = true
    /// Ask once while setting up, and once more later, whether Valerie should be the default browser.
    public var askDefaultBrowser = true
    /// Pick the spaces' colors on the phone, and while setting it up.
    public var spaceColors = true
    /// Make, rename and remove spaces on the phone, and give them icons.
    public var spaceEditing = true
    /// A space can ask for Face ID before it shows.
    public var spaceLock = true
    public var asksSpaceColors = true
    /// Ask your computer's AI for changes to Valerie, and from the menus of what you want changed.
    public var customizes = true
    public var customizeInMenus = true
    public var customizeInTour = true
    /// Apple's model on the phone may filter a page and compare tabs, and the address offers both.
    public var onDeviceAI = true
    public var suggestsOnDeviceAI = true
    /// It may also answer questions about the page.
    public var asksPage = true
    /// How big websites are, in percent.
    public var textSize = 100.0
    /// What Page Tools offers, in order (`PAGE_TOOLS` in src/phone_requests.rs).
    public enum PageTool: String, Sendable, CaseIterable {
        case reader, readLater = "read_later", translate, askPage = "ask_page", hideElement = "hide_element", miniPlayer = "mini_player", copyMarkdown = "copy_markdown", sendTab = "send_tab", extensions, textSize = "text_size", darkPage = "dark_page"
        case adBlocking = "ad_blocking", desktopSite = "desktop_site", print, savePDF = "save_pdf", forgetSite = "forget_site"
    }
    public var pageTools = PageTool.allCases
    public var locksPrivate = true
    public var coversPrivate = true
    /// "Ad Blocking" in Settings.
    public var adBlockingButton = true
    /// What may carry new copies of the filter lists without being asked.
    public enum ListDownloads: String, Sendable { case any, wifi, never }
    public var adListDownloads = ListDownloads.any
    public var pictureMenu = true
    public var linkPreview = true
    public var historyButton = true
    public var importButton = true
    /// "Report a Bug" in Settings and in the search field.
    public var reportButton = true
    public var iconChoice = true
    public var websiteLink = true
    /// "Support Valerie" in Settings.
    public var tips = true
    public var tipMessages: [String] = []
    public var readingList = true
    public var pageWindows = true
    public var extensions = true
    public var handsOff = true
    /// Siri, the Shortcuts app and Control Center may use Valerie, and read the link and title of the page on screen.
    public var shortcuts = true
    public var shortcutsReadPage = true
    public var buttons: [CustomButton] = []
    /// The command or the button's name for each gesture that does something.
    public var gestures: [PhoneGesture: String] = [:]
    public var widgets: [CustomWidget] = []
    public var scripts: [CustomScript] = []
}

/// Valerie's settings as the phone uses them: the shared defaults with the synced config.yaml on top.
public struct AppConfig: Sendable, Equatable {
    public private(set) var raw: YAMLValue
    public private(set) var searchEngine: String
    public private(set) var siteSearch: SiteSearch
    public private(set) var newTabURL: String
    public private(set) var startPage: String
    /// Where the list of extensions to add comes from.
    public private(set) var marketplaceIndex: String
    public private(set) var liquidGlass: Bool
    public private(set) var archiveAfterHours: Double
    public private(set) var stripTracking: Bool
    public private(set) var trackingParams: [String]
    public private(set) var spaces: [SpaceConfig]
    public private(set) var routes: [Route]
    public private(set) var themes: [String: Theme]
    public private(set) var blockAds: Bool
    public private(set) var blockingAllowed: [String]
    /// The filter lists, and how many days a copy of one is good for.
    public private(set) var filterLists: [String]
    public private(set) var filterDays: Double
    public private(set) var allowsFraudChecks: Bool
    /// Your own `rules:` that block or hide something.
    public private(set) var rules: [SiteRule]
    public private(set) var syncEncrypted: Bool
    public private(set) var offersICloud: Bool
    public private(set) var syncDelaySeconds: Double
    public private(set) var sendTabs: Bool
    public private(set) var mobile: MobileConfig
    public private(set) var newTabsOnTop: Bool
    public private(set) var pinnedHint: Bool
    public private(set) var closedTabGoesHome: Bool
    public private(set) var iCloudKeychain: Bool
    public private(set) var logins: LoginConfig
    /// nil is `auto`: only when they work.
    public private(set) var offerPasskeys: Bool?
    /// Say so when a site asks for a passkey that this device can't give it.
    public private(set) var passkeyNote: Bool
    public private(set) var shortcuts: [Shortcut]
    public private(set) var web: WebConfig
    public private(set) var reports: ReportConfig
    public private(set) var asksUsageAtSetup: Bool
    public private(set) var whatsNewOpens: Bool
    public private(set) var whatsNewUsageCard: Bool

    public static let standard = AppConfig(yaml: "")

    private static let base = (try? YAMLValue(yaml: Defaults.yaml)) ?? .map([:])

    /// A file that can't be read at all leaves the defaults in place: a typo made on the Mac must not break the phone.
    public init(yaml: String) {
        let user: YAMLValue
        do { user = try YAMLValue(yaml: yaml) } catch {
            Log.line("config", "couldn't read the synced settings, using the defaults: \(error)")
            user = .null
        }
        self.init(raw: user.map == nil ? Self.base : Self.base.merging(user))
    }

    init(raw: YAMLValue) {
        let d = Self.base
        func pick<T>(_ path: [String], _ get: (YAMLValue) -> T?) -> T? {
            get(path.reduce(raw) { $0[$1] }) ?? get(path.reduce(d) { $0[$1] })
        }
        self.raw = raw
        searchEngine = pick(["search_engine"]) { $0.string.flatMap { $0.contains("%s") ? $0 : nil } } ?? "https://www.google.com/search?q=%s"
        siteSearch = SiteSearch(raw, engine: searchEngine)
        newTabURL = pick(["new_tab_url"], \.string) ?? ""
        startPage = pick(["start_page"], \.string) ?? "logo"
        marketplaceIndex = pick(["plugin_marketplace", "index"], \.string) ?? ""
        liquidGlass = pick(["liquid_glass"], \.bool) ?? false
        archiveAfterHours = max(0, pick(["tabs", "archive_after_hours"], \.double) ?? 24)
        stripTracking = pick(["privacy", "strip_tracking"], \.bool) ?? true
        trackingParams = pick(["privacy", "tracking_params"], \.strings) ?? []
        blockAds = pick(["content_blocking", "enabled"], \.bool) ?? true
        blockingAllowed = pick(["content_blocking", "allow"], \.strings) ?? []
        filterLists = pick(["content_blocking", "lists"], \.strings) ?? []
        filterDays = max(0.1, pick(["content_blocking", "refresh_days"], \.double) ?? 3)
        allowsFraudChecks = pick(["content_blocking", "allow_fraud_checks"], \.bool) ?? true
        rules = (raw["rules"].list ?? []).compactMap(SiteRule.init)
        syncEncrypted = pick(["sync", "encrypt"], \.bool) ?? true
        offersICloud = pick(["sync", "offer_icloud"], \.bool) ?? false
        syncDelaySeconds = max(1, pick(["sync", "delay_seconds"], \.double) ?? 10)
        sendTabs = pick(["sync", "send_tabs"], \.bool) ?? true

        newTabsOnTop = pick(["tabs", "new_tab_position"], \.string) == "top"
        pinnedHint = raw["sidebar"]["pinned_hint"].bool ?? true
        iCloudKeychain = raw["passwords"]["icloud_keychain"].bool ?? true
        logins = LoginConfig(raw)
        // YAML reads a bare `on` or `off` as true or false.
        offerPasskeys = raw["passwords"]["offer_passkeys"].bool ?? raw["passwords"]["offer_passkeys"].string.flatMap { ["on": true, "off": false][$0] }
        passkeyNote = raw["passwords"]["passkey_note"].bool ?? true
        closedTabGoesHome = raw["sidebar"]["closed_tab_goes_home"].bool ?? true
        shortcuts = Shortcut.all(raw["keybindings"])
        web = WebConfig(raw)
        reports = ReportConfig(raw["triage"], or: d["triage"])
        asksUsageAtSetup = pick(["usage_numbers", "ask_at_setup"], \.bool) ?? true
        whatsNewOpens = pick(["whats_new", "open_after_update"], \.bool) ?? true
        whatsNewUsageCard = pick(["whats_new", "usage_card"], \.bool) ?? true

        var themes: [String: Theme] = [:]
        for (name, t) in raw["themes"].map ?? [:] { themes[name] = Theme(t) }
        self.themes = themes

        func themeRef(_ y: YAMLValue) -> ThemeRef? { y.string.map(ThemeRef.named) ?? Theme(y).map(ThemeRef.inline) }
        func spaceList(_ y: YAMLValue) -> [SpaceConfig] {
            var seen = Set<String>()
            return (y.list ?? []).compactMap { s in
                guard let name = s["name"].string, !name.isEmpty, seen.insert(name).inserted else { return nil }
                return SpaceConfig(name: name, profile: s["profile"].string, theme: themeRef(s["theme"]), icon: s["icon"].string, settings: s["settings"])
            }
        }
        let configured = spaceList(raw["spaces"])
        spaces = configured.isEmpty ? spaceList(d["spaces"]) : configured
        routes = (raw["routes"].list ?? []).compactMap { r in
            guard let m = r["match"].string, let s = r["space"].string else { return nil }
            return Route(pattern: m, space: s)
        }

        var m = MobileConfig()
        m.opensInMobile = pick(["mobile", "open_in"]) { $0.string.flatMap { ["mobile": true, "last_used": false][$0] } } ?? m.opensInMobile
        m.edgeToEdge = pick(["mobile", "edge_to_edge"], \.bool) ?? m.edgeToEdge
        m.spaceEnabled = pick(["mobile", "space", "enabled"], \.bool) ?? m.spaceEnabled
        m.spaceName = pick(["mobile", "space", "name"]) { $0.string.flatMap { $0.isEmpty ? nil : $0 } } ?? m.spaceName
        m.spaceIcon = pick(["mobile", "space", "icon"], \.string) ?? m.spaceIcon
        m.spaceTheme = pick(["mobile", "space", "theme"], themeRef) ?? m.spaceTheme
        m.spaceGlass = raw["mobile"]["space"]["liquid_glass"].bool
        m.spacePosition = pick(["mobile", "space", "position"]) { $0.string.flatMap(MobileConfig.Position.init) } ?? m.spacePosition
        m.spaceArchiveAfterHours = max(0, pick(["mobile", "space", "archive_after_hours"], \.double) ?? m.spaceArchiveAfterHours)
        m.spaceSites = pick(["mobile", "space", "sites"], \.strings) ?? []
        m.spaceButtons = pick(["mobile", "space", "buttons"], \.bool) ?? m.spaceButtons
        m.bar = pick(["mobile", "bar", "position"]) { $0.string.flatMap(MobileConfig.Bar.init) } ?? m.bar
        m.hideBarOnScroll = pick(["mobile", "bar", "hide_on_scroll"], \.bool) ?? m.hideBarOnScroll
        m.stripSearchButton = pick(["mobile", "bar", "strip_search_button"], \.bool) ?? m.stripSearchButton
        m.saveButton = pick(["mobile", "bar", "save_button"], \.bool) ?? m.saveButton
        m.reloadButton = pick(["mobile", "bar", "reload_button"], \.bool) ?? m.reloadButton
        m.backAlways = pick(["mobile", "bar", "back_button"]) { $0.string.flatMap { ["always": true, "when_useful": false][$0] } } ?? m.backAlways
        m.spaceButton = pick(["mobile", "bar", "space_button"], \.bool) ?? m.spaceButton
        m.tabListFromBottom = pick(["mobile", "tab_list_from"]) { $0.string.flatMap { ["bottom": true, "side": false][$0] } } ?? m.tabListFromBottom
        m.todayLabels = pick(["mobile", "today_labels"], \.bool) ?? m.todayLabels
        m.spaceIcons = min(20, max(0, Int(pick(["mobile", "space_icons"], \.double) ?? Double(m.spaceIcons))))
        m.sideGrip = pick(["mobile", "side_grip"], \.bool) ?? m.sideGrip
        m.stripSwipe = pick(["mobile", "strip_space_swipe"]) { $0.string.flatMap(MobileConfig.StripSwipe.init) } ?? m.stripSwipe
        m.barGap = min(120, max(0, pick(["mobile", "bar", "bottom_gap"], \.double) ?? m.barGap))
        m.leftHanded = pick(["mobile", "left_handed"], \.bool) ?? m.leftHanded
        m.unfoldedDesktop = pick(["mobile", "unfolded_desktop_sites"], \.bool) ?? m.unfoldedDesktop
        m.readerBook = pick(["mobile", "reader_book"], \.bool) ?? m.readerBook
        m.unfoldedAtTheSide = pick(["mobile", "unfolded_sideways"]) { $0.string.flatMap { ["side": true, "as_upright": false][$0] } } ?? m.unfoldedAtTheSide
        m.clockGlass = pick(["mobile", "clock_glass"]) { $0.string.flatMap(MobileConfig.ClockGlass.init) } ?? m.clockGlass
        m.clockHidesForButtons = pick(["mobile", "clock_hides_for_buttons"], \.bool) ?? m.clockHidesForButtons
        m.foldedFullScreen = pick(["mobile", "folded_full_screen"], \.bool) ?? m.foldedFullScreen
        m.unfoldedFullScreen = pick(["mobile", "unfolded_full_screen"], \.bool) ?? m.unfoldedFullScreen
        m.blankSwipe = pick(["mobile", "unfolded_blank_swipe"]) { $0.string.flatMap(MobileConfig.BlankSwipe.init) } ?? m.blankSwipe
        m.endSwipeCloses = pick(["mobile", "end_swipe_closes"], \.bool) ?? m.endSwipeCloses
        m.privateButton = pick(["mobile", "private_button"], \.bool) ?? m.privateButton
        m.sidebarSpaceName = pick(["mobile", "sidebar_space_name"], \.bool) ?? m.sidebarSpaceName
        m.fillTileRows = pick(["mobile", "fill_tile_rows"], \.bool) ?? m.fillTileRows
        m.sidebarSaveButton = pick(["mobile", "sidebar_save_button"], \.bool) ?? m.sidebarSaveButton
        m.hiddenSidebarOpensSheet = pick(["mobile", "hidden_sidebar_opens"]) { $0.string.flatMap { ["sheet": true, "sidebar": false][$0] } } ?? m.hiddenSidebarOpensSheet
        m.pullDownCloses = pick(["mobile", "pull_down_list"]) { $0.string.flatMap { ["close": true, "sync": false][$0] } } ?? m.pullDownCloses
        m.spaceSwipe = pick(["mobile", "space_swipe"]) { $0.string.flatMap(MobileConfig.SpaceSwipe.init) } ?? m.spaceSwipe
        m.swipesOnFolders = pick(["mobile", "space_swipe_on_folders"], \.bool) ?? m.swipesOnFolders
        m.dragChangesSpace = pick(["mobile", "tab_drag_changes_space"], \.bool) ?? m.dragChangesSpace
        m.tabCloseButtons = pick(["mobile", "tab_close_buttons"], \.bool) ?? m.tabCloseButtons
        m.tabGrid = pick(["mobile", "tab_grid"], \.bool) ?? m.tabGrid
        m.keepsForms = pick(["mobile", "keep_forms"], \.bool) ?? m.keepsForms
        m.savedTabMinus = pick(["mobile", "minus_for_saved_tabs"], \.bool) ?? m.savedTabMinus
        m.swipeCloses = pick(["mobile", "swipe_closes"], \.bool) ?? m.swipeCloses
        m.swipeKeeps = pick(["mobile", "swipe_keeps"], \.bool) ?? m.swipeKeeps
        m.tabMenuAfter = min(10, max(0, pick(["mobile", "tab_menu_after"], \.double) ?? m.tabMenuAfter))
        m.doubleTapLink = pick(["mobile", "double_tap_link"], MobileConfig.LinkTap.init) ?? m.doubleTapLink
        m.twoFingerTapLink = pick(["mobile", "two_finger_tap_link"], MobileConfig.LinkTap.init) ?? m.twoFingerTapLink
        m.doubleTapPage = pick(["mobile", "double_tap_page"], MobileConfig.PageTap.init) ?? m.doubleTapPage
        m.swipesAnywhere = pick(["mobile", "page_swipe"]) { $0.string.flatMap { ["anywhere": true, "edge": false][$0] } } ?? m.swipesAnywhere
        // YAML reads a bare `off` as false.
        m.doubleTapSearches = pick(["mobile", "double_tap_controls"]) { $0.bool ?? $0.string.flatMap { ["command_bar": true, "off": false][$0] } } ?? m.doubleTapSearches
        m.doubleTapSavedTab = pick(["mobile", "double_tap_saved_tab"], MobileConfig.TabTap.init) ?? m.doubleTapSavedTab
        m.doubleTapTab = pick(["mobile", "double_tap_tab"], MobileConfig.TabTap.init).flatMap { $0 == .close ? nil : $0 } ?? m.doubleTapTab
        m.doubleTapWait = min(2, max(0.1, pick(["mobile", "double_tap_wait"], \.double) ?? m.doubleTapWait))
        m.savedAddressOpensTab = pick(["mobile", "address_on_saved_tab"]) { $0.string.flatMap { ["new_tab": true, "this_tab": false][$0] } } ?? m.savedAddressOpensTab
        m.haptics = pick(["mobile", "haptics"], HapticLevel.init) ?? m.haptics
        m.liveTabs = min(20, max(1, Int(pick(["mobile", "live_tabs"], \.double) ?? Double(m.liveTabs))))
        m.downloadsFolder = pick(["mobile", "downloads", "folder"]) { $0.string.flatMap { ["downloads": true, "valerie": false][$0] } } ?? m.downloadsFolder
        m.downloadsMenu = pick(["mobile", "downloads", "menu"], \.bool) ?? m.downloadsMenu
        m.fromOtherDevices = pick(["mobile", "from_other_devices"], \.bool) ?? m.fromOtherDevices
        m.agentsAtWork = pick(["mobile", "agents_at_work"], \.bool) ?? m.agentsAtWork
        m.searchSuggestions = pick(["mobile", "search_suggestions"], \.bool) ?? m.searchSuggestions
        m.searchFieldLow = pick(["mobile", "search", "field"]) { $0.string.flatMap { ["bottom": true, "top": false][$0] } } ?? m.searchFieldLow
        m.searchTopHit = pick(["mobile", "search", "top_hit"], \.bool) ?? m.searchTopHit
        m.searchSavedFirst = pick(["mobile", "search", "saved_first"], \.bool) ?? m.searchSavedFirst
        m.searchButtons = pick(["mobile", "search", "buttons"], \.bool) ?? m.searchButtons
        m.searchCloseButton = pick(["mobile", "search", "close_button"], \.bool) ?? m.searchCloseButton
        m.askAI = pick(["mobile", "search", "ask_ai"]) { $0.bool == false || $0.string == "off" ? "" : $0.string } ?? m.askAI
        m.privateSearchEngine = pick(["mobile", "private_tabs", "search_engine"], \.string).flatMap { $0.contains("%s") ? $0 : nil } ?? m.privateSearchEngine
        m.searchOpensKeyboard = pick(["mobile", "search", "keyboard_on_open"], \.bool) ?? m.searchOpensKeyboard
        m.sidebar = pick(["mobile", "sidebar"]) { $0.string.flatMap(MobileConfig.Sidebar.init) } ?? m.sidebar
        m.sidebarSide = pick(["mobile", "sidebar_side"]) { $0.string.flatMap(MobileConfig.Side.init) } ?? m.sidebarSide
        m.sidebarCornerRadius = min(60, max(0, pick(["mobile", "sidebar_corner_radius"], \.double) ?? m.sidebarCornerRadius))
        m.clockInSidebar = pick(["mobile", "clock_in_sidebar"], \.bool) ?? m.clockInSidebar
        m.tour = pick(["mobile", "tour"], \.bool) ?? m.tour
        m.firstTourShort = pick(["mobile", "first_tour"], \.string).map { $0 != "full" } ?? m.firstTourShort
        m.setupCleanPage = pick(["mobile", "setup", "clean_page"], \.bool) ?? m.setupCleanPage
        m.setupBookmarks = pick(["mobile", "setup", "bookmarks"], \.bool) ?? m.setupBookmarks
        m.setupSync = pick(["mobile", "setup", "sync"], \.bool) ?? m.setupSync
        m.setupEndsInSearch = pick(["mobile", "setup", "ends_in_search"], \.bool) ?? m.setupEndsInSearch
        m.askNotifications = pick(["mobile", "ask_notifications"], \.bool) ?? m.askNotifications
        m.askDefaultBrowser = pick(["mobile", "ask_default_browser"], \.bool) ?? m.askDefaultBrowser
        m.spaceColors = pick(["mobile", "space_colors"], \.bool) ?? m.spaceColors
        m.spaceEditing = pick(["mobile", "space_editing"], \.bool) ?? m.spaceEditing
        m.spaceLock = pick(["mobile", "space_lock"], \.bool) ?? m.spaceLock
        m.asksSpaceColors = pick(["mobile", "ask_space_colors"], \.bool) ?? m.asksSpaceColors
        m.customizes = pick(["mobile", "customize", "enabled"], \.bool) ?? m.customizes
        m.customizeInMenus = pick(["mobile", "customize", "hold_menu"], \.bool) ?? m.customizeInMenus
        m.customizeInTour = pick(["mobile", "customize", "in_tour"], \.bool) ?? m.customizeInTour
        m.onDeviceAI = pick(["mobile", "on_device_ai", "enabled"], \.bool) ?? m.onDeviceAI
        m.suggestsOnDeviceAI = pick(["mobile", "on_device_ai", "suggestions"], \.bool) ?? m.suggestsOnDeviceAI
        m.asksPage = pick(["mobile", "ask_page"], \.bool) ?? m.asksPage
        m.textSize = min(300, max(50, pick(["mobile", "text_size"], \.double) ?? m.textSize))
        m.pageTools = pick(["mobile", "page_tools"], \.strings).map { $0.compactMap(MobileConfig.PageTool.init) } ?? m.pageTools
        m.locksPrivate = pick(["mobile", "private_tabs", "lock"], \.bool) ?? m.locksPrivate
        m.coversPrivate = pick(["mobile", "private_tabs", "cover"], \.bool) ?? m.coversPrivate
        m.adBlockingButton = pick(["mobile", "ad_blocking_button"], \.bool) ?? m.adBlockingButton
        m.adListDownloads = pick(["mobile", "ad_list_downloads"]) { $0.string.flatMap(MobileConfig.ListDownloads.init) } ?? m.adListDownloads
        m.pictureMenu = pick(["mobile", "picture_menu"], \.bool) ?? m.pictureMenu
        m.linkPreview = pick(["mobile", "link_preview"], \.bool) ?? m.linkPreview
        m.historyButton = pick(["mobile", "history_button"], \.bool) ?? m.historyButton
        m.iconChoice = pick(["mobile", "icon_choice"], \.bool) ?? m.iconChoice
        m.websiteLink = pick(["mobile", "website_link"], \.bool) ?? m.websiteLink
        m.tips = pick(["mobile", "tips", "enabled"], \.bool) ?? m.tips
        m.tipMessages = pick(["mobile", "tips", "messages"], \.strings) ?? m.tipMessages
        m.importButton = pick(["mobile", "import_button"], \.bool) ?? m.importButton
        m.reportButton = pick(["mobile", "report_button"], \.bool) ?? m.reportButton
        m.readingList = pick(["mobile", "reading_list"], \.bool) ?? m.readingList
        m.pageWindows = pick(["mobile", "page_windows"], \.bool) ?? m.pageWindows
        m.extensions = pick(["mobile", "extensions"], \.bool) ?? m.extensions
        m.handsOff = pick(["mobile", "handoff"], \.bool) ?? m.handsOff
        m.shortcuts = pick(["mobile", "outside", "shortcuts"], \.bool) ?? m.shortcuts
        m.shortcutsReadPage = pick(["mobile", "outside", "current_page"], \.bool) ?? m.shortcutsReadPage
        var names = Set<String>()
        m.buttons = (raw["mobile"]["buttons"].list ?? []).compactMap(CustomButton.init).filter { names.insert($0.name).inserted }
        for g in PhoneGesture.allCases {
            // YAML reads a bare `off` as false.
            if let does = raw["mobile"]["gestures"][g.rawValue].string, !["off", "false"].contains(does) { m.gestures[g] = does }
        }
        m.widgets = (raw["mobile"]["widgets"].list ?? []).compactMap(CustomWidget.init)
        m.scripts = (raw["mobile"]["scripts"].list ?? []).compactMap(CustomScript.init)
        mobile = m
    }

    /// These settings with one space's own `settings` on top (`Config::for_space` on the desktop).
    public func forSpace(_ name: String) -> AppConfig {
        guard let over = spaces.first(where: { $0.name == name })?.settings, over.map != nil else { return self }
        return AppConfig(raw: raw.merging(over))
    }

    /// Liquid Glass in the space of that name.
    public func liquidGlass(in name: String) -> Bool { spaces.first { $0.name == name }?.settings["liquid_glass"].bool ?? liquidGlass }

    public func theme(_ ref: ThemeRef?) -> Theme {
        switch ref {
        case .inline(let t): t
        case .named(let n): themes[n] ?? Theme.preset(n) ?? .midnight
        case nil: .midnight
        }
    }

    /// The look of the space at `index` (`theme_for` on the desktop): its own, else the next preset in turn.
    public func theme(forSpace name: String, at index: Int) -> Theme {
        if let ref = spaces.first(where: { $0.name == name })?.theme { return theme(ref) }
        let names = Defaults.presets.map(\.name) + themes.keys.sorted()
        return theme(.named(names[index % names.count]))
    }
}
