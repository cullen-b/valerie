#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// The one bar: the space, the site and your tabs. Swipe along it to change space, pull it up (or tap the tab count) for
/// the space's tabs, tap the site to search or go somewhere.
struct Bar: View {
    var edge: StageLayout.Edge
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.layoutDirection) private var direction
    @State private var axis: Axis?

    var body: some View {
        let vertical = edge != .bottom
        let row = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        row {
            SpaceButton()
            if vertical {
                BackButton()
                Spacer(minLength: 0)
                Button { browser.commandBar = browser.activeTab == nil ? .newTab : .thisTab } label: {
                    Image(systemName: "magnifyingglass").font(.system(size: 18, weight: .semibold)).target(52, 52)
                }
                .accessibilityLabel("Search or go to a site")
                .contextMenu { PageMenu() }
                ReloadButton()
                Spacer(minLength: 0)
            } else {
                Pill()
            }
            TabCount()
        }
        .buttonStyle(.press)
        .foregroundStyle(look.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) { if !vertical { ProgressLine() } }
        .clipShape(Capsule())
        .glass(Capsule(), look: look)
        .contentShape(Capsule())
        .simultaneousGesture(drag(vertical))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bar")
        .accessibilityAction(named: "Next space") { browser.go(toSpace: browser.state.activeSpace + 1) }
        .accessibilityAction(named: "Previous space") { browser.go(toSpace: browser.state.activeSpace - 1) }
    }

    /// Along the bar changes space with the page following your finger; up (or inwards) opens the tabs.
    private func drag(_ vertical: Bool) -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { v in
                if axis == nil { axis = abs(v.translation.width) > abs(v.translation.height) ? .horizontal : .vertical }
                guard axis == .horizontal, !vertical else { return }
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { browser.between = position(v.translation.width) }
            }
            .onEnded { v in
                defer { axis = nil }
                if axis == .horizontal, !vertical {
                    settle(position(v.predictedEndTranslation.width))
                } else if vertical ? abs(v.predictedEndTranslation.width) > 60 : v.predictedEndTranslation.height < -50 {
                    withAnimation(Motion.move) { browser.drawerOpen = true }
                }
            }
    }

    private func position(_ dx: CGFloat) -> Double {
        let here = Double(browser.state.activeSpace), last = Double(browser.state.spaces.count - 1)
        // The bar is short, so the page moves further than the finger.
        let p = here - Double(direction == .leftToRight ? dx : -dx) / 220
        let held = min(max(p, here - 1), here + 1)
        return held < 0 ? held * 0.25 : held > last ? last + (held - last) * 0.25 : held
    }

    private func settle(_ end: Double) {
        let here = browser.state.activeSpace
        let next = min(max(abs(end - Double(here)) > 0.4 ? here + (end > Double(here) ? 1 : -1) : here, 0), browser.state.spaces.count - 1)
        if next != here { Haptic.tap(browser.config.mobile.haptics) }
        withAnimation(Motion.space) { browser.between = Double(next) } completion: {
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) {
                browser.finishSwipe(to: next)
            }
        }
    }
}

private struct SpaceButton: View {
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
        } label: {
            SpaceIcon(icon: browser.icon(at: i), name: name, size: 19).foregroundStyle(look.accentText)
                .contentTransition(.opacity).target(52, 52)
        } primaryAction: {
            browser.home()
            withAnimation(Motion.move) { browser.drawerOpen = false }
        }
        .accessibilityLabel("\(name) space")
        .accessibilityHint("Goes to its start page. Hold for all spaces.")
    }
}

struct BackButton: View {
    @Environment(Browser.self) private var browser
    var body: some View {
        if let p = browser.activePage, p.canGoBack {
            Button { p.web.goBack() } label: { Image(systemName: "chevron.backward").font(.system(size: 17, weight: .semibold)).target(40, 52) }
                .contextMenu {
                    ForEach(Array(p.web.backForwardList.backList.reversed().prefix(8).enumerated()), id: \.offset) { _, item in
                        Button { p.web.go(to: item) } label: { Text(verbatim: item.title?.isEmpty == false ? item.title! : Routing.site(item.url.absoluteString)) }
                    }
                }
                .accessibilityLabel("Back").transition(.opacity)
        }
    }
}

struct ReloadButton: View {
    @Environment(Browser.self) private var browser
    var body: some View {
        if let p = browser.activePage {
            Button { p.loading ? p.web.stopLoading() : p.reload() } label: {
                Image(systemName: p.loading ? "xmark" : "arrow.clockwise").font(.system(size: 15, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace)).target(40, 52)
            }
            .accessibilityLabel(p.loading ? "Stop" : "Reload").transition(.opacity)
        }
    }
}

private struct Pill: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let id = browser.activeTab
        HStack(spacing: 0) {
            ZStack { BackButton() }.frame(width: 40)
            Button { browser.commandBar = id == nil ? .newTab : .thisTab } label: {
                SiteName().frame(maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
            }
            .contextMenu { PageMenu() }
            ZStack { ReloadButton() }.frame(width: 40)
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
                    if tab.url.hasPrefix("http://") || browser.activePage?.secure == false {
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

private struct TabCount: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let n = browser.space.today.count
        Button { withAnimation(Motion.move) { browser.drawerOpen = true } } label: {
            Text(verbatim: "\(n)").font(.system(size: 13, weight: .bold, design: .rounded)).monospacedDigit().contentTransition(.numericText())
                .padding(.horizontal, 5).frame(minWidth: 24, minHeight: 24)
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(look.text, lineWidth: 1.8))
                .target(52, 52)
        }
        .contextMenu {
            Button("New Tab", systemImage: "plus") { browser.home(); browser.commandBar = .newTab }
            if let c = browser.state.closed.first { Button("Reopen \(c.tab.displayTitle)", systemImage: "arrow.uturn.backward") { browser.reopen() } }
            if let id = browser.activeTab { Button("Close This Tab", systemImage: "xmark", role: .destructive) { browser.close(id) } }
        }
        .accessibilityLabel(n == 1 ? "1 open tab" : "\(n) open tabs")
        .accessibilityIdentifier("tabs")
    }
}

private struct ProgressLine: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let p = browser.activePage
        GeometryReader { g in
            Rectangle().fill(look.tint).frame(width: g.size.width * (p?.progress ?? 0))
        }
        .frame(height: 2.5)
        .opacity(p?.loading == true ? 1 : 0)
        .animation(.easeOut(duration: 0.25), value: p?.progress)
        .animation(.easeOut(duration: 0.3), value: p?.loading)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// What you can do with the page on screen.
struct PageMenu: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        if let id = browser.activeTab, let tab = browser.state.tabs[id], let page = browser.activePage {
            Button("Copy Link", systemImage: "doc.on.doc") { browser.copy(tab.url) }
            Button("Share…", systemImage: "square.and.arrow.up") { page.share() }
            Button("Find on Page", systemImage: "doc.text.magnifyingglass") { page.web.findInteraction?.presentFindNavigator(showingReplace: false) }
            if page.canGoForward { Button("Forward", systemImage: "chevron.forward") { page.web.goForward() } }
            Button("Reload", systemImage: "arrow.clockwise") { page.reload() }
            Toggle("Desktop Site", systemImage: "desktopcomputer", isOn: Binding(get: { tab.desktopSite }, set: { browser.setDesktopSite($0, for: id) }))
            Divider()
            TabMenu(id: id)
        }
    }
}

#endif
