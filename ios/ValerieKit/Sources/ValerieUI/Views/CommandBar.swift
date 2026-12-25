#if canImport(UIKit)
import SwiftUI
import ValerieCore
import VisionKit

/// Search, addresses, open tabs, saved tabs, history and other devices in one field. It grows up from the keyboard, with the
/// best match nearest your thumb. With `mobile.search.field: top` a big screen has it near the top, like the desktop.
struct CommandBarLayer: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var away = true
    /// An iPad's small keyboard is somewhere over the page, so the field can't stand on it.
    @State private var loose = false

    var body: some View {
        ZStack {
            if let mode = browser.commandBar {
                Color.black.opacity(look.light ? 0.2 : 0.45).ignoresSafeArea().onTapGesture { browser.commandBar = nil }
                    .accessibilityLabel("Close").accessibilityAddTraits(.isButton).transition(.opacity)
                let wide = width == .regular, top = wide && (loose || !browser.config.mobile.searchFieldLow)
                LooseKeyboard(loose: $loose).ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
                CommandBar(mode: mode, wide: wide, top: top)
                    .animation(still ? Motion.fade : Motion.move, value: top)
                    .transition(still ? .opacity : top ? .scale(scale: 0.97).combined(with: .opacity) : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.fade, value: browser.commandBar)
        .onChange(of: phase, initial: true) { _, now in
            if now == .background { away = true }
            if now == .active, away { away = false; typeAtOnce() }
        }
    }

    /// With `mobile.search.keyboard_on_open`, coming to the Mobile space's start page is enough to type.
    private func typeAtOnce() {
        guard browser.config.mobile.searchOpensKeyboard, browser.device.welcomed, browser.tour == nil, browser.sheet == nil,
              browser.space.kind == .mobile, browser.activeTab == nil, browser.commandBar == nil else { return }
        browser.commandBar = .newTab
    }
}

/// Says whether the keyboard floats instead of filling the bottom of the window.
private struct LooseKeyboard: UIViewRepresentable {
    @Binding var loose: Bool

    final class Probe: UIView {
        var changed: (Bool) -> Void = { _ in }
        private let keys = UIView()
        private var last = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            keyboardLayoutGuide.followsUndockedKeyboard = true
            keys.isHidden = true
            keys.translatesAutoresizingMaskIntoConstraints = false
            addSubview(keys)
            let g = keyboardLayoutGuide
            NSLayoutConstraint.activate([keys.topAnchor.constraint(equalTo: g.topAnchor), keys.bottomAnchor.constraint(equalTo: g.bottomAnchor),
                                         keys.leadingAnchor.constraint(equalTo: g.leadingAnchor), keys.trailingAnchor.constraint(equalTo: g.trailingAnchor)])
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            let k = keys.frame, now = k.height > 100 && k.width > 0 && k.width < bounds.width * 0.75
            guard now != last, window != nil else { return }
            last = now
            Task { [changed] in changed(now) }
        }
    }

    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ v: Probe, context: Context) { v.changed = { loose = $0 } }
    static func dismantleUIView(_ v: Probe, coordinator: ()) { Task { [changed = v.changed] in changed(false) } }
}

private struct CommandBar: View {
    var mode: CommandBarMode
    /// There's room around it: an open iPhone Duo, an iPad.
    var wide: Bool
    /// The field is at the top of the panel and the panel near the top of the screen; otherwise both are by the keyboard.
    var top: Bool
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var text = ""
    @State private var edited = false
    @State private var search = CommandSearch([])
    @State private var suggestions: [String] = []
    /// What you typed most likely means this page: Return opens it.
    @State private var hit: CommandItem?
    @State private var pace = Pace()
    /// How tall the results are, and how much of that shows.
    @State private var listHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0
    /// What's free between the top of the screen and the keyboard.
    @State private var room: CGFloat = 0

    private enum Part { case actions, list, tiles, line, field }

    var body: some View {
        // The whole bar fits between the top of the screen and the keyboard, whatever is in it: the list gives way, never the
        // field.
        GeometryReader { g in
            panel.padding(.horizontal, 8).padding(.bottom, top ? CommandSearch.tapOut(room: g.size.height) : wide ? 12 : 8).padding(.top, margin(g))
                .frame(width: g.size.width, height: g.size.height, alignment: top ? .top : .bottom)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 }
        .onAppear {
            if mode == .thisTab { text = browser.activeTab.flatMap { browser.state.tabs[$0]?.url } ?? "" }
            search = CommandSearch(items(), savedFirst: browser.config.mobile.searchSavedFirst)
        }
        // A second quick tap on the address asks for something new instead.
        .onChange(of: mode) { _, now in if now == .newTab { (text, edited, hit) = ("", false, nil) } }
        .onDisappear { pace.report() }
        .task(id: text) {
            let typed = text.trimmingCharacters(in: .whitespaces)
            guard edited, browser.space.kind != .private, browser.config.mobile.searchSuggestions else { return suggestions = [] }
            // The last answer stays only as far as it still fits, so nothing under your thumb is about something else.
            suggestions.removeAll { typed.isEmpty || !$0.localizedCaseInsensitiveContains(typed) }
            let start = ContinuousClock.now
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
            let found = await Suggestions.fetch(typed, searchEngine: browser.searchEngine)
            guard !Task.isCancelled else { return }
            suggestions = found
            if !found.isEmpty { pace.suggested.append((.now - start).milliseconds) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { browser.commandBar = nil }
    }

    /// Never at the edge, and never all the height: there's always room to tap beside the panel, which closes it.
    private func margin(_ g: GeometryProxy) -> CGFloat {
        if top { return max(16, min(72, g.size.height * 0.1)) }
        return CommandSearch.tapOut(room: g.size.height)
    }

    private var panel: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous), parts: [Part] = [.actions, .list, .tiles, .line, .field]
        return VStack(spacing: 0) {
            // One list of parts in either order, so that the field stays the same one, with its text and keyboard, when it turns.
            ForEach(top ? parts.reversed() : parts, id: \.self) { part in
                switch part {
                case .actions: pageActions
                case .list: list
                case .tiles: if !savedTiles.isEmpty { SavedGrid(ids: savedTiles) { open($0) }.padding(.horizontal, 8).layoutPriority(1) }
                case .line: line
                case .field: field
                }
            }
        }
        .background { PanelBack(shape: shape) }
        .overlay(shape.strokeBorder(look.light ? Color.white.opacity(0.7) : .white.opacity(0.12), lineWidth: 0.75).allowsHitTesting(false))
        .clipShape(shape)
        .shadow(color: .black.opacity(0.3), radius: 28, y: 10)
        .accessibilityElement(children: .contain).accessibilityIdentifier("command-bar")
        .frame(maxWidth: 600)
    }

    private var list: some View {
        let rows = results, cut = listHeight > shownHeight + 1, near: UnitPoint = top ? .top : .bottom
        return ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(top ? rows : rows.reversed()) { item in
                        ResultRow(item: item, best: item.id == rows.first?.id && edited) { choose(item) }
                    }
                }
                .padding(8).id("rows")
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .scrollIndicators(.hidden).defaultScrollAnchor(near).scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.never)
            .frame(maxHeight: min(listHeight, wide ? 420 : 396))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
            // The best ones stay next to the field when the keyboard comes up or the list changes.
            .onChange(of: [listHeight, shownHeight]) { reader.scrollTo("rows", anchor: near) }
            .onChange(of: rows.map(\.id)) { reader.scrollTo("rows", anchor: near) }
        }
        // Rows fade out where the list goes on, instead of being cut through.
        .mask(alignment: top ? .bottom : .top) {
            LinearGradient(stops: [.init(color: .black.opacity(cut ? 0 : 1), location: 0), .init(color: .black, location: cut ? min(0.5, 28 / max(1, shownHeight)) : 0)],
                           startPoint: top ? .bottom : .top, endPoint: top ? .top : .bottom)
        }
    }

    private var showsActions: Bool { !edited && mode == .thisTab && browser.activeTab != nil }

    /// What the model on this phone can do with the page, where there's room for it.
    private var offers: Bool { showsActions && browser.config.mobile.suggestsOnDeviceAI && browser.offersModel && room > 330 }

    @ViewBuilder private var pageActions: some View {
        if showsActions {
            VStack(spacing: 0) {
                PageActions()
                if offers { ModelOffers() }
            }
            .layoutPriority(1)
        }
    }

    private var line: some View { Rectangle().fill(look.line).frame(height: 1) }

    private var field: some View {
        HStack(spacing: 4) {
            if closes {
                Button { browser.commandBar = nil } label: { Image(systemName: "xmark").font(.system(size: 15, weight: .medium)).foregroundStyle(look.dim).target() }
                    .buttonStyle(.press).accessibilityLabel("Close").accessibilityIdentifier("close-search")
            }
            AddressField(text: $text, edited: $edited, hit: $hit, look: look, pace: pace, complete: complete, second: { !edited && mode == .thisTab && browser.secondKey() }) { enter() }
            if !text.isEmpty {
                Button { (text, edited, hit) = ("", true, nil) } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 18)).foregroundStyle(look.dim).target() }
                    .buttonStyle(.press).accessibilityLabel("Clear text")
            }
            if shortcuts { Shortcuts(search: text.isEmpty) { choose(CommandItem(kind: .go(isAddress: Routing.isAddress($0)), title: $0, url: "")) } }
        }
        .padding(.leading, closes ? 6 : 20).padding(.trailing, text.isEmpty && !shortcuts ? 20 : 6)
        .layoutPriority(1)
    }

    private var closes: Bool { browser.config.mobile.searchCloseButton }

    private var query: String { edited ? text : "" }

    /// Other ways to fill the field, until you type.
    private var shortcuts: Bool { browser.config.mobile.searchButtons && (text.isEmpty || !edited) }

    /// The Mobile space's saved sites, as you know them from its start page, until you type.
    private var savedTiles: [TabID] {
        guard browser.config.mobile.searchSavedFirst, browser.space.kind == .mobile, query.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        // The first ones, in your order; the others are in the list.
        let rows = CommandSearch.tileRows(room: room, actions: showsActions, offers: offers)
        return Array(browser.state.tiles(in: browser.state.activeSpace).filter { $0 != browser.activeTab }.prefix(5 * rows))
    }

    private func complete(_ typed: String) -> CommandSearch.TopHit? { browser.config.mobile.searchTopHit ? search.topHit(for: typed) : nil }

    private func open(_ id: TabID) {
        browser.go(to: id)
        browser.commandBar = nil
        browser.showTabs(false)
    }

    private var results: [CommandItem] {
        let tiles = Set(savedTiles.compactMap { browser.state.tabs[$0] }.map { $0.pinnedURL ?? $0.url })
        var rows = search.results(for: query, limit: 14, skipping: tiles)
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty, let go = rows.first else { return rows }
        let sites = browser.config.forSpace(browser.space.name).siteSearch, change = wish.map { CommandItem(kind: .customize, title: $0, url: "") }
        if let bang = sites.bang(in: query, { Browser.bangs }) { return CommandSearch.rows(for: bang, typed: query, wish: change, go: go) }
        // The search is still there: with some search engines a ! has a meaning of its own.
        if let change { return [change, go] }
        if browser.config.mobile.customizes, query.count > 2, "customize valerie".hasPrefix(query.lowercased()) {
            rows.insert(CommandItem(kind: .customize, title: "", url: ""), at: 1)
        }
        if let job = modelJob { rows.insert(job, at: 1) }
        if browser.config.mobile.reportButton, CommandSearch.meansReport(query) { rows.insert(CommandItem(kind: .report, title: "", url: ""), at: 1) }
        if let hit {
            rows.removeAll { $0.id == hit.id || $0.url == hit.url }
            rows.insert(hit, at: 0)
            let extra = suggestions.map { CommandItem(kind: .suggestion, title: $0, url: "") }
            return elsewhere(sites, rows.prefix(5) + extra + rows.dropFirst(5))
        }
        let extra = suggestions.map { CommandItem(kind: .suggestion, title: $0, url: "") }
        // Right under what you typed, but after a tab or page that clearly matches.
        return elsewhere(sites, [go] + rows.dropFirst().prefix(5) + extra + rows.dropFirst(6))
    }

    /// With the same words for another site, when you began with its name, and for an AI.
    private func elsewhere(_ sites: SiteSearch, _ rows: [CommandItem]) -> [CommandItem] {
        let typed = query.trimmingCharacters(in: .whitespaces)
        return CommandSearch.adding(site: sites.site(in: typed), ask: sites.hit(on: browser.askAI, typed), to: rows, typed: typed)
    }

    /// What you'd like changed about Valerie: what you type after a "!".
    private var wish: String? {
        let t = query.trimmingCharacters(in: .whitespaces)
        return browser.config.mobile.customizes && t.hasPrefix("!") ? t.dropFirst().trimmingCharacters(in: .whitespaces) : nil
    }

    /// "filter …" and "compare", for those who'd rather type.
    private var modelJob: CommandItem? {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard q.count > 2, browser.offersModel else { return nil }
        if browser.activePage != nil, q.hasPrefix("filter ") || "filter this page".hasPrefix(q) {
            let more = q.hasPrefix("filter ") && !"filter this page".hasPrefix(q)
            return CommandItem(kind: .filter, title: more ? query.trimmingCharacters(in: .whitespaces) : "", url: "")
        }
        return "compare tabs".hasPrefix(q) || "compare my tabs".hasPrefix(q) ? CommandItem(kind: .compare, title: "", url: "") : nil
    }

    /// Open tabs first, then saved ones, other devices and history. Private tabs only see themselves.
    private func items() -> [CommandItem] {
        let s = browser.state, hidden = browser.space.kind == .private
        func tab(_ id: TabID, _ kind: CommandItem.Kind, _ space: Space) -> CommandItem? {
            guard let t = s.tabs[id], id != browser.activeTab else { return nil }
            return CommandItem(kind: kind, title: t.displayTitle, url: t.url, detail: space.name)
        }
        if hidden { return browser.space.today.compactMap { tab($0, .tab($0), browser.space) } }
        var out: [CommandItem] = []
        let order = [s.activeSpace] + s.spaces.indices.filter { $0 != s.activeSpace }
        for i in order where s.spaces[i].kind != .private && !browser.hides(i) {
            out += s.spaces[i].today.sorted { (s.tabs[$0]?.lastActive ?? 0) > (s.tabs[$1]?.lastActive ?? 0) }.compactMap { tab($0, .tab($0), s.spaces[i]) }
        }
        out = Array(out.prefix(80))
        for i in order where s.spaces[i].kind != .private && !browser.hides(i) {
            out += s.savedTabs(in: i).compactMap { tab($0, .saved($0), s.spaces[i]) }
        }
        out += s.shownFavorites.compactMap { tab($0, .saved($0), browser.space) }
        out += browser.config.mobile.buttons.map { CommandItem(kind: .button, title: $0.name, url: "valerie-button:" + $0.name) }
        out += browser.fromOtherDevices.map { CommandItem(kind: .synced(device: $0.device), title: $0.tab.title, url: $0.tab.url, detail: $0.device) }
        out += browser.history.entries.prefix(2000).map { CommandItem(kind: .history, title: $0.title.isEmpty ? Routing.site($0.url) : $0.title, url: $0.url, visits: $0.visits) }
        out += browser.closedShown.map { CommandItem(kind: .closed($0.id), title: $0.tab.displayTitle, url: $0.tab.url) }
        return out
    }

    /// Return on the untouched address just loads the page again.
    private func enter() {
        guard !edited, mode == .thisTab, let page = browser.activePage else { return choose(results.first) }
        page.reload()
        browser.commandBar = nil
        browser.showTabs(false)
    }

    private func choose(_ item: CommandItem?) {
        let staysSaved = browser.config.mobile.savedAddressOpensTab && browser.activeTab.map(browser.state.isSaved) == true
        let newTab = mode == .newTab || browser.activeTab == nil || staysSaved
        guard let item else { return browser.commandBar = nil }
        switch item.kind {
        case .filter, .compare:
            browser.commandBar = nil
            browser.showTabs(false)
            return item.kind == .filter ? browser.filterPage(item.title) : browser.compareTabs()
        case .report: return browser.reportBug()
        case .customize, .button:
            browser.commandBar = nil
            if item.kind == .button { return browser.config.mobile.buttons.first { $0.name == item.title }.map(browser.run) ?? () }
            return browser.sync.isOn && !browser.sync.needsPassphrase && browser.sync.status != .locked ? browser.ask(item.title) : browser.customize()
        case .go, .suggestion: browser.go(item.title, newTab: newTab)
        case .site, .ask: browser.go(item.url, newTab: newTab)
        case .tab(let id), .saved(let id): browser.go(to: id)
        case .closed(let id): browser.reopen(id)
        case .history, .synced: newTab ? { _ = browser.open(item.url, title: item.title) }() : browser.go(item.url, newTab: false)
        }
        browser.commandBar = nil
        browser.showTabs(false)
    }
}

private struct ResultRow: View {
    var item: CommandItem
    var best: Bool
    var run: () -> Void
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        Button(action: run) {
            HStack(spacing: 12) {
                mark.frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title).font(.body).foregroundStyle(look.text).lineLimit(1)
                    if let d = detail { Text(verbatim: d).font(.caption).foregroundStyle(look.dim).lineLimit(1) }
                }
                Spacer(minLength: 0)
                if let tag { Text(verbatim: tag).font(.caption).foregroundStyle(look.dim).lineLimit(1).fixedSize() }
            }
            .padding(.horizontal, 12).frame(minHeight: 50)
            .background(best ? look.active : .clear, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.press).accessibilityElement(children: .combine).accessibilityIdentifier(best ? "best-result" : "result")
    }

    @ViewBuilder private var mark: some View {
        switch item.kind {
        case .go(let address): Image(systemName: address ? "arrow.up.forward" : "magnifyingglass").font(.system(size: 16, weight: .semibold)).foregroundStyle(look.accentText)
        case .suggestion: Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(look.dim)
        case .customize: Image(systemName: "wand.and.stars").font(.system(size: 16, weight: .semibold)).foregroundStyle(look.accentText)
        case .filter: Image(systemName: "line.3.horizontal.decrease").font(.system(size: 16, weight: .semibold)).foregroundStyle(look.accentText)
        case .ask: Image(systemName: "sparkles").font(.system(size: 16, weight: .semibold)).foregroundStyle(look.accentText)
        case .compare: Image(systemName: "tablecells").font(.system(size: 16, weight: .semibold)).foregroundStyle(look.accentText)
        case .report: Image(systemName: "ladybug").font(.system(size: 16, weight: .semibold)).foregroundStyle(look.accentText)
        case .button: OwnIcon(icon: browser.config.mobile.buttons.first { $0.name == item.title }?.icon ?? "", size: 16).foregroundStyle(look.accentText)
        default: SiteIcon(url: item.url, title: item.title, size: 24, fetches: fetches)
        }
    }

    /// Icons come for what's in your lists, not for every page you once visited.
    private var fetches: Bool {
        switch item.kind {
        case .tab, .saved, .synced: browser.space.kind != .private
        default: false
        }
    }

    /// A page without a title of its own goes by its site's name, so the address isn't there twice.
    private var title: String {
        switch item.kind {
        case .go, .suggestion, .button, .site, .ask: item.title
        case .customize: item.title.isEmpty ? String(localized: "Customize Valerie") : item.title
        case .filter: item.title.isEmpty ? String(localized: "Filter This Page") : item.title
        case .compare: String(localized: "Compare Tabs")
        case .report: String(localized: "Report a Bug")
        default: [item.url, Routing.site(item.url)].contains(item.title) || item.title.isEmpty ? Routing.name(item.url) : item.title
        }
    }

    private var detail: String? {
        switch item.kind {
        case .go(let address): address ? String(localized: "Open this address") : String(localized: "Search")
        case .suggestion: nil
        case .customize: item.title.isEmpty ? String(localized: "Ask your computer’s AI for a change") : String(localized: "Customize Valerie")
        case .button: String(localized: "Your button")
        case .site: item.title == item.detail ? String(localized: "Open this site") : String(localized: "Search \(item.detail)")
        case .ask: String(localized: "Ask \(item.detail)")
        case .filter: item.title.isEmpty ? String(localized: "Keep or hide what you describe") : String(localized: "Filter This Page")
        case .compare: String(localized: "Prices and other facts side by side")
        case .report: String(localized: "Tell us what went wrong with Valerie")
        default: Routing.site(item.url)
        }
    }

    private var tag: String? {
        switch item.kind {
        // Only where it isn't from the space you're in.
        case .tab, .saved, .synced: item.detail == browser.space.name ? nil : item.detail
        case .closed: String(localized: "Closed")
        default: nil
        }
    }
}

/// Saved sites in two rows at most, a thumb's width each.
private struct SavedGrid: View {
    var ids: [TabID]
    var open: (TabID) -> Void
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 5), spacing: 4) {
            ForEach(ids, id: \.self) { id in
                if let tab = browser.state.tabs[id] {
                    Button { open(id) } label: {
                        VStack(spacing: 5) {
                            SiteIcon(url: tab.savedURL, title: tab.displayTitle, size: 30)
                            Text(verbatim: tab.savedName).font(.caption2).foregroundStyle(look.dim).lineLimit(1).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        }
                        .padding(.horizontal, 2).frame(maxWidth: .infinity, minHeight: 64).contentShape(Rectangle())
                    }
                    .buttonStyle(.press).accessibilityElement(children: .combine).accessibilityIdentifier("saved-tile")
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// Paste, scan a code, speak: for what's quicker to bring than to type.
private struct Shortcuts: View {
    /// Nothing is in the field, so there's room for all of them.
    var search: Bool
    var paste: (String) -> Void
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    /// Asks whether there's text, not what it is, so iOS shows no notice.
    @State private var canPaste = UIPasteboard.general.hasStrings

    var body: some View {
        HStack(spacing: 0) {
            if search {
                if DataScannerViewController.isSupported { button("qrcode.viewfinder", "Scan a QR code") { browser.sheet = .scanner } }
                button("mic", "Search by voice") { browser.sheet = .voice }
            }
            if canPaste {
                // The system's own button, so there's no "allow paste" question.
                PasteButton(payloadType: String.self) { texts in
                    if let t = texts.first?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { Task { paste(String(t.prefix(2000))) } }
                }
                .labelStyle(.iconOnly).buttonBorderShape(.circle).controlSize(.small).tint(look.tint).target()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIPasteboard.changedNotification)) { _ in canPaste = UIPasteboard.general.hasStrings }
    }

    private func button(_ symbol: String, _ label: LocalizedStringKey, _ run: @escaping () -> Void) -> some View {
        Button { browser.commandBar = nil; run() } label: { Image(systemName: symbol).font(.system(size: 17, weight: .medium)).foregroundStyle(look.text).target() }
            .buttonStyle(.press).accessibilityLabel(label)
    }
}

/// How quick the bar was, as one line in the log when it closes.
private final class Pace {
    private let opened = ContinuousClock.now
    private var focused: Int?
    private var typed: [Int] = []
    var suggested: [Int] = []

    func ready() { if focused == nil { focused = (.now - opened).milliseconds } }

    /// Call it on each keystroke: it waits until the main thread has drawn what came of it.
    func stroke() {
        let start = ContinuousClock.now
        let seen = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, .max) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.typed.append((.now - start).milliseconds) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), seen, .commonModes)
    }

    func report() {
        func middle(_ a: [Int]) -> String { a.isEmpty ? "-" : "\(a.sorted()[a.count / 2]) ms (slowest \(a.max()!))" }
        Log.line("speed", "search: field ready in \(focused ?? -1) ms, \(typed.count) keystrokes to results \(middle(typed)), suggestions after \(middle(suggested))")
    }
}

/// The page's own actions in one row that always fits.
private struct PageActions: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        if let id = browser.activeTab, let tab = browser.state.tabs[id], let page = browser.activePage {
            HStack(spacing: 6) {
                if browser.space.kind == .mobile {
                    if browser.canSavePage { action(browser.pageSaved ? "Saved" : "Save", browser.pageSaved ? "bookmark.fill" : "bookmark") { browser.savePage() } }
                } else if browser.state.place(of: id)?.section == .today, !browser.isPrivate(id) {
                    action("Pin", "pin") { browser.move(id, to: .pinned) }
                }
                action("Copy Link", "doc.on.doc") { browser.copy(tab.url) }
                action("Share", "square.and.arrow.up") { after { page.share() } }
                action("Find", "doc.text.magnifyingglass") { after { page.find() } }
                if !browser.pageTools.isEmpty {
                    action("Tools", "wrench.and.screwdriver") { after { browser.sheet = .pageTools } }
                } else { action(browser.isDesktop(id) ? "Mobile Site" : "Desktop Site", browser.isDesktop(id) ? "iphone" : "desktopcomputer") { browser.setDesktopSite(!browser.isDesktop(id), for: id) } }
            }
            .padding(8)
        }
    }

    /// The sheet or find bar can only come up once the keyboard and this bar are gone.
    private func after(_ run: @escaping () -> Void) { Task { try? await Task.sleep(for: .milliseconds(250)); run() } }

    private func action(_ title: LocalizedStringKey, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button { browser.commandBar = nil; run() } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium)).frame(height: 22)
                Text(title).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
            .foregroundStyle(look.text).padding(.horizontal, 2).frame(maxWidth: .infinity, minHeight: 52)
            .background(look.tile, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.press)
    }
}

/// The two jobs for the model on this phone, in the same style as the row above.
private struct ModelOffers: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: 6) {
            if browser.activePage?.problem == nil { offer("Filter This Page", "line.3.horizontal.decrease") { browser.filterPage() } }
            if browser.comparable.count > 1 { offer("Compare Tabs", "tablecells") { browser.compareTabs() } }
        }
        .padding(.horizontal, 8).padding(.bottom, 6)
    }

    private func offer(_ title: LocalizedStringKey, _ symbol: String, _ run: @escaping () -> Void) -> some View {
        Button { browser.commandBar = nil; run() } label: {
            Label(title, systemImage: symbol).font(.footnote.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(look.text).padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 40)
                .background(look.tile, in: RoundedRectangle(cornerRadius: 14, style: .continuous)).contentShape(Rectangle())
        }
        .buttonStyle(.press)
    }
}

/// A text field that opens with its address selected and the right keyboard. What `complete` finds goes in behind the
/// caret, selected, so that the next letter replaces it and Delete takes it away.
private struct AddressField: UIViewRepresentable {
    @Binding var text: String
    @Binding var edited: Bool
    @Binding var hit: CommandItem?
    var look: Theme
    var pace: Pace
    var complete: (String) -> CommandSearch.TopHit?
    /// The keyboard may already be under your finger at the second of two quick taps on the address.
    var second: () -> Bool
    var submit: () -> Void

    final class Field: UITextField {
        var ready: () -> Void = {}
        private var appeared = false
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, !appeared else { return }
            appeared = true
            becomeFirstResponder()
            Task { selectAll(nil); ready() }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: AddressField
        /// What you typed yourself, without the rest that was filled in.
        var typed = ""
        private var filling = false
        init(_ p: AddressField) { parent = p }

        func textFieldShouldReturn(_ f: UITextField) -> Bool {
            parent.submit()
            return false
        }

        func textField(_ f: UITextField, shouldChangeCharactersIn range: NSRange, replacementString s: String) -> Bool { !parent.second() }

        func changed(_ f: UITextField) {
            parent.pace.stroke()
            let now = f.text ?? "", more = now.count > typed.count, words = now.count > typed.count + 1
            parent.edited = true
            typed = now
            parent.text = now
            parent.hit = nil
            // Not while a Japanese or Chinese word is being put together, in the middle of the text, or after Delete.
            guard more, f.markedTextRange == nil, let end = f.selectedTextRange?.end, f.compare(end, to: f.endOfDocument) == .orderedSame,
                  let h = parent.complete(now), !words || h.rest.isEmpty || !Routing.isAddress(now) else { return }
            parent.hit = h.item
            guard !h.rest.isEmpty else { return }
            filling = true
            f.text = now + h.rest
            if let from = f.position(from: f.beginningOfDocument, offset: (now as NSString).length) { f.selectedTextRange = f.textRange(from: from, to: f.endOfDocument) }
            filling = false
        }

        /// A tap in the field, or an arrow key, takes the filled-in rest as typed.
        func textFieldDidChangeSelection(_ f: UITextField) {
            guard !filling, let full = f.text, full != typed, full.hasPrefix(typed), f.selectedTextRange?.isEmpty == true, f.markedTextRange == nil else { return }
            Task { [self] in
                guard f.text == full, typed != full, f.selectedTextRange?.isEmpty == true else { return }
                typed = full
                parent.text = full
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> Field {
        let f = Field(), c = context.coordinator
        f.delegate = c
        f.ready = { [pace] in pace.ready() }
        f.addAction(UIAction { [weak f] _ in if let f { c.changed(f) } }, for: .editingChanged)
        f.keyboardType = .webSearch
        f.returnKeyType = .go
        f.autocorrectionType = .no
        f.autocapitalizationType = .none
        f.spellCheckingType = .no
        f.smartQuotesType = .no
        f.smartDashesType = .no
        f.enablesReturnKeyAutomatically = true
        f.adjustsFontForContentSizeCategory = true
        f.font = .preferredFont(forTextStyle: .body)
        f.accessibilityIdentifier = "address"
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return f
    }

    /// Left to itself, a text field takes all the height there is, and the results are left with none.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView f: Field, context: Context) -> CGSize? {
        CGSize(width: proposal.replacingUnspecifiedDimensions().width, height: max(54, f.intrinsicContentSize.height + 20))
    }

    func updateUIView(_ f: Field, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.typed != text {
            context.coordinator.typed = text
            f.text = text
        }
        f.textColor = UIColor(look.fg)
        f.tintColor = UIColor(look.accentText)
        f.keyboardAppearance = look.light ? .light : .dark
        f.attributedPlaceholder = NSAttributedString(string: String(localized: "Search or go to a site"), attributes: [.foregroundColor: UIColor(look.fg).withAlphaComponent(0.5)])
    }
}
#endif
