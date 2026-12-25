#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// The bar at the bottom: reload, back, the page and your tabs, in reach of one thumb. Tap the site to search or go somewhere,
/// swipe along the bar to change space, swipe it up (or tap the tab count) for the space's tabs.
struct Bar: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var timer = HoverTimer()

    var body: some View {
        let m = browser.config.mobile, left = browser.leftHanded
        HStack(spacing: 0) {
            if left {
                TabCount()
                OwnBarButtons()
            } else {
                if m.spaceButton { SpaceButton() }
                if m.reloadButton, browser.activeTab != nil { ZStack { ReloadButton(width: 52) }.frame(width: 52) }
            }
            Pill()
            if left {
                if m.reloadButton, browser.activeTab != nil { ZStack { ReloadButton(width: 52) }.frame(width: 52) }
                if m.spaceButton { SpaceButton() }
            } else {
                OwnBarButtons()
                TabCount()
            }
        }
        .buttonStyle(.press)
        .foregroundStyle(look.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) { ProgressLine() }
        .clipShape(Capsule())
        .glass(Capsule(), look: look)
        .contentShape(Capsule())
        .modifier(BarSwipes(edge: .bottom, pulls: browser.listIsSidebar ? .sidebar(width: 240) : .tabs))
        .onDrop(of: BarDrop.types, delegate: BarDrop(browser: browser, timer: timer) { browser.showList(true) })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bar")
        .modifier(SpaceActions())
        .tourSpot(.bar)
    }
}

/// VoiceOver's way to swipe the controls.
struct SpaceActions: ViewModifier {
    @Environment(Browser.self) private var browser
    func body(content: Content) -> some View {
        content
            .accessibilityAction(named: "Next space") { browser.go(toSpace: browser.state.activeSpace + 1) }
            .accessibilityAction(named: "Previous space") { browser.go(toSpace: browser.state.activeSpace - 1) }
    }
}

struct SpaceButton: View {
    var height: CGFloat = 52
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let near = Int((browser.between ?? Double(browser.state.activeSpace)).rounded())
        let i = min(max(near, 0), browser.state.spaces.count - 1), name = browser.state.spaces[i].name
        Menu {
            ForEach(Array(browser.state.spaces.enumerated()), id: \.offset) { n, s in
                Toggle(isOn: Binding(get: { n == browser.state.activeSpace }, set: { _ in browser.go(toSpace: n) })) {
                    Text(verbatim: "\(browser.icon(at: n))  \(s.name)")
                }
            }
            Divider()
            if browser.state.spaces.contains(where: { $0.kind == .private }) {
                Button("Close Private Tabs", systemImage: "eye.slash") { browser.endPrivate() }
            } else {
                Button("New Private Tab", systemImage: "eye.slash") { browser.startPrivate() }
            }
            Button("Settings", systemImage: "gearshape") { browser.sheet = .settings }
            ChangeThis("the space button in the bar")
        } label: {
            SpaceIcon(icon: browser.icon(at: i), name: name, size: 19).foregroundStyle(look.accentText)
                .contentTransition(.opacity).target(52, height)
        } primaryAction: {
            browser.home()
            browser.showTabs(false)
        }
        .accessibilityLabel("\(name) space")
        .accessibilityHint("Goes to its start page. Hold for all spaces.")
    }
}

struct BackButton: View {
    var width: CGFloat = 44
    @Environment(Browser.self) private var browser
    var body: some View {
        let page = browser.activePage, can = page?.canStepBack == true
        if can || browser.config.mobile.backAlways {
            Button { page?.stepBack() } label: { Image(systemName: "chevron.backward").font(.system(size: 17, weight: .semibold)).opacity(can ? 1 : 0.32).target(width, 52) }
                .disabled(!can).contextMenu {
                    if can, let page { StepMenu(page: page, back: true) }
                    ChangeThis("the back button in the bar")
                }
                .accessibilityLabel("Back").transition(.opacity).animation(Motion.fade, value: can)
        }
    }
}

struct ReloadButton: View {
    var width: CGFloat = 44
    var height: CGFloat = 52
    @Environment(Browser.self) private var browser
    var body: some View {
        if let p = browser.activePage {
            Button { p.loading ? p.web.stopLoading() : p.reload() } label: {
                Image(systemName: p.loading ? "xmark" : "arrow.clockwise").font(.system(size: 15, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace)).target(width, height)
            }
            .contextMenu { ChangeThis("the reload button in the bar") }
            .accessibilityLabel(p.loading ? "Stop" : "Reload").transition(.opacity)
        }
    }
}

private struct Pill: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let id = browser.activeTab, m = browser.config.mobile, saves = id != nil && m.saveButton, reloads = id != nil && m.reloadButton
        // How much wider the buttons after the name are than those before it: the name stays in the middle of the bar.
        // With buttons of your own there's no room for that, and it takes what's left.
        let lean = browser.buttons(.bar).isEmpty ? (saves ? 96.0 : 52) - (m.spaceButton ? 52 : 0) - (reloads ? 52 : 0) - (id == nil ? 0 : 40) : 0
        let left = browser.leftHanded
        HStack(spacing: 0) {
            if left { if saves { SaveButton(width: 44, height: 52).tourSpot(.save) } } else if id != nil { ZStack { BackButton(width: 40) }.frame(width: 40) }
            Button { browser.askAddress() } label: {
                Group {
                    if id == nil, browser.between == nil {
                        // With no page there's nothing to name, so the whole middle is the search field.
                        Label("Search or go to a site", systemImage: "magnifyingglass").labelStyle(SearchLabel()).foregroundStyle(look.dim)
                    } else {
                        SiteName()
                    }
                }
                .padding((lean > 0) != left ? .leading : .trailing, m.spaceButton && reloads ? 0 : abs(lean))
                .frame(maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
            }
            .accessibilityIdentifier("search").contextMenu { PageMenu() }.tourSpot(.search)
            if left { if id != nil { ZStack { BackButton(width: 40) }.frame(width: 40) } } else if saves { SaveButton(width: 44, height: 52).tourSpot(.save) }
        }
    }

    private struct SearchLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 8) {
                configuration.icon.font(.system(size: 15, weight: .semibold))
                configuration.title.font(.body).lineLimit(1).minimumScaleFactor(0.8)
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
    }
}

struct SiteName: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let near = browser.between.map { Int($0.rounded()) }.flatMap { $0 != browser.state.activeSpace && browser.state.spaces.indices.contains($0) ? $0 : nil }
        Group {
            if let near {
                Text(verbatim: browser.state.spaces[near].name)
            } else if let id = browser.activeTab, let tab = browser.state.tabs[id] {
                let site = Routing.site(tab.url)
                HStack(spacing: 5) {
                    if browser.activePage?.problem == nil, tab.url.hasPrefix("http://") || browser.activePage?.secure == false {
                        Image(systemName: "lock.open.fill").font(.system(size: 11)).foregroundStyle(look.dim).accessibilityLabel("Not secure")
                    }
                    Text(verbatim: site.isEmpty ? tab.displayTitle : site)
                }
            } else {
                Text("Search or go").foregroundStyle(look.dim)
            }
        }
        .font(.body.weight(.medium)).dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .lineLimit(1).truncationMode(.middle)
        .animation(nil, value: near)
    }
}

struct TabCount: View {
    var height: CGFloat = 52
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let n = browser.space.today.count
        Button { browser.toggleList() } label: {
            Text(verbatim: "\(n)").font(.system(size: 13, weight: .bold, design: .rounded)).monospacedDigit().contentTransition(.numericText())
                .padding(.horizontal, 5).frame(minWidth: 24, minHeight: 24)
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(look.text, lineWidth: 1.8))
                .keyframeAnimator(initialValue: 1.0, trigger: browser.tabsOpenedBehind) { $0.scaleEffect(reduceMotion ? 1 : $1) } keyframes: { _ in
                    SpringKeyframe(1.28, duration: 0.14)
                    SpringKeyframe(1, duration: 0.3)
                }
                .target(52, height)
        }
        .contextMenu {
            if browser.activeTab != nil { Button("Start Page", systemImage: "house") { browser.home(); browser.showTabs(false) } }
            NewTabMenu()
            if browser.config.mobile.tabGrid { Button("All Tabs as Pictures", systemImage: "square.grid.2x2") { browser.openGrid() } }
            if browser.config.mobile.historyButton { Button("History", systemImage: "clock") { browser.sheet = .history } }
            if browser.config.mobile.readingList { Button("Reading List", systemImage: "eyeglasses") { browser.sheet = .readingList } }
            if let c = browser.closedShown.first { Button("Reopen \(c.tab.displayTitle)", systemImage: "arrow.uturn.backward") { browser.reopen(c.id) } }
            if let id = browser.activeTab { Button("Close This Tab", systemImage: "xmark", role: .destructive) { browser.close(id) } }
            ChangeThis("the button with the tab count, which opens the tab list")
        }
        .accessibilityLabel(n == 1 ? "1 open tab" : "\(n) open tabs").accessibilityValue(Text(verbatim: browser.space.name))
        .accessibilityIdentifier("tabs")
    }
}

/// Ways to start a tab, for whatever button starts one.
struct NewTabMenu: View {
    @Environment(Browser.self) private var browser
    var body: some View {
        Button("New Tab", systemImage: "plus") { browser.home(); browser.commandBar = .newTab }
        if !browser.state.spaces.contains(where: { $0.kind == .private }) {
            Button("New Private Tab", systemImage: "eye.slash") { browser.startPrivate(); browser.commandBar = .newTab }
        }
    }
}

private struct ProgressLine: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    /// What the line shows: it grows smoothly, and starts again from the left without first shrinking back.
    @State private var shown = 0.0
    private struct Step: Equatable { var tab: TabID?; var progress: Double }

    var body: some View {
        let p = browser.activePage
        GeometryReader { g in
            Rectangle().fill(look.tint).frame(width: g.size.width * shown)
        }
        .frame(height: 2.5)
        .opacity(p?.loading == true ? 1 : 0)
        .animation(.easeOut(duration: 0.3), value: p?.loading)
        .onChange(of: Step(tab: browser.activeTab, progress: p?.progress ?? 0), initial: true) { old, now in
            if now.tab == old.tab, now.progress > old.progress { withAnimation(.easeOut(duration: 0.25)) { shown = now.progress } } else { shown = now.progress }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// What you can do with the page on screen.
struct PageMenu: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        if let id = browser.activeTab, let tab = browser.state.tabs[id], let page = browser.activePage {
            if browser.canSavePage, browser.space.kind == .mobile {
                Button(browser.pageSaved ? "Remove from \(browser.space.name)" : "Save to \(browser.space.name)", systemImage: browser.pageSaved ? "bookmark.slash" : "bookmark") { browser.savePage() }
            }
            Button("Copy Link", systemImage: "doc.on.doc") { browser.copy(tab.url) }
            Button("Share…", systemImage: "square.and.arrow.up") { page.share() }
            if browser.config.mobile.downloadsMenu {
                if page.isFile, let url = page.web.url { Button("Download This File", systemImage: "arrow.down.circle") { page.save(url) } }
                Button("Downloads", systemImage: "tray.and.arrow.down") { browser.sheet = .downloads }
            }
            Button("Find on Page", systemImage: "doc.text.magnifyingglass") { page.find() }
            if !browser.pageTools.isEmpty { Button("Page Tools…", systemImage: "wrench.and.screwdriver") { browser.sheet = .pageTools } }
            if page.canGoForward { Button("Forward", systemImage: "chevron.forward") { page.web.goForward() } }
            Button("Reload", systemImage: "arrow.clockwise") { page.reload() }
            Toggle("Desktop Site", systemImage: "desktopcomputer", isOn: Binding(get: { browser.isDesktop(id) }, set: { browser.setDesktopSite($0, for: id) }))
            OpenInWindow(id: id)
            Divider()
            TabMenu(id: id, link: false)
        }
        OwnMenuButtons()
        ChangeThis("the address and search field in the bar")
    }
}

#endif
