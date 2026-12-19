#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// The space's tabs, pulled up from the bar: only as tall as what's in it, so everything stays near your thumb.
struct Drawer: View {
    var bottom: CGFloat
    var height: CGFloat
    var width: CGFloat
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var listHeight: CGFloat = 260
    @State private var pulled: CGFloat = 0

    private static let footer: CGFloat = 60
    private static let grip: CGFloat = 22

    var body: some View {
        let open = browser.drawerOpen
        ZStack(alignment: .bottom) {
            Color.black.opacity(open ? (look.light ? 0.22 : 0.42) * (1 - min(0.8, pulled / 400)) : 0)
                .contentShape(Rectangle()).onTapGesture { close() }
                .allowsHitTesting(open)
                .accessibilityLabel("Close").accessibilityAddTraits(.isButton).accessibilityHidden(!open)
            if open { panel.transition(.move(edge: .bottom)) }
        }
        .animation(Motion.move, value: open)
        .onChange(of: open) { if open { pulled = 0 } }
    }

    private var panel: some View {
        let most = height * 0.86 - Self.footer - Self.grip - max(bottom - 10, 6)
        let shape = UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28, style: .continuous)
        return VStack(spacing: 0) {
            Capsule().fill(look.text.opacity(0.24)).frame(width: 36, height: 5).frame(maxWidth: .infinity).frame(height: Self.grip)
                .contentShape(Rectangle()).gesture(pull)
                .accessibilityHidden(true)
            SpacePager(height: $listHeight, opened: close).frame(height: min(max(listHeight, 160), most))
            SyncNotice()
            SpaceSwitcher().frame(height: Self.footer).simultaneousGesture(pull)
        }
        .padding(.bottom, max(bottom - 10, 6))
        .frame(maxWidth: min(width, 560))
        .background { Backdrop().clipShape(shape) }
        .overlay(shape.stroke(look.light ? Color.white.opacity(0.6) : .white.opacity(0.1), lineWidth: 0.75).allowsHitTesting(false))
        .clipShape(shape)
        .shadow(color: .black.opacity(look.light ? 0.16 : 0.4), radius: 30, y: -4)
        .offset(y: pulled)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { close() }
    }

    private var pull: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { v in
                if abs(v.translation.height) > abs(v.translation.width) { pulled = max(0, v.translation.height) }
            }
            .onEnded { v in
                if v.predictedEndTranslation.height > 140, pulled > 0 { close() } else { withAnimation(Motion.move) { pulled = 0 } }
            }
    }

    private func close() { withAnimation(Motion.move) { browser.drawerOpen = false } }
}

/// The row of spaces with settings on one side and a new tab on the other.
struct SpaceSwitcher: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: 2) {
            Button { browser.sheet = .settings } label: { Image(systemName: "gearshape").font(.system(size: 17, weight: .medium)).target() }
                .accessibilityLabel("Settings")
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 2) {
                        ForEach(Array(browser.state.spaces.enumerated()), id: \.offset) { i, s in
                            let here = i == browser.state.activeSpace
                            Button { browser.go(toSpace: i) } label: {
                                SpaceIcon(icon: browser.icon(at: i), name: s.name, size: 17)
                                    .foregroundStyle(here ? look.accentText : look.dim)
                                    .frame(width: 38, height: 38)
                                    .background(here ? look.active : .clear, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    .target()
                            }
                            .accessibilityLabel(Text(verbatim: s.name)).accessibilityAddTraits(here ? .isSelected : [])
                            .contextMenu { if s.kind == .private { Button("Close Private Tabs", systemImage: "xmark", role: .destructive) { browser.endPrivate() } } }
                        }
                        if !browser.state.spaces.contains(where: { $0.kind == .private }) {
                            Button { browser.startPrivate() } label: { Image(systemName: "eye.slash").font(.system(size: 14, weight: .medium)).opacity(0.75).target() }
                                .accessibilityLabel("Private tabs")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal).defaultScrollAnchor(.center)
                .onChange(of: browser.state.activeSpace) { _, i in withAnimation { reader.scrollTo(i) } }
            }
            Button {
                browser.home()
                browser.commandBar = .newTab
                withAnimation(Motion.move) { browser.drawerOpen = false }
            } label: { Image(systemName: "plus").font(.system(size: 19, weight: .semibold)).target() }
                .accessibilityLabel("New tab")
        }
        .foregroundStyle(look.text).buttonStyle(.press).padding(.horizontal, 10)
    }
}

/// One line, only when sync needs you.
struct SyncNotice: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        if browser.sync.status == .locked {
            Button { browser.sheet = .sync } label: {
                Label("Enter your sync passphrase", systemImage: "key").font(.footnote.weight(.semibold)).foregroundStyle(look.accentText)
                    .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.press)
        }
    }
}

/// The sidebar beside the page when there's room: the desktop's, with touch-sized rows.
struct Sidebar: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 0) {
                Button { withAnimation(Motion.move) { browser.sidebarShown = false } } label: { Image(systemName: "sidebar.leading").target() }
                    .accessibilityLabel("Hide sidebar")
                Spacer()
                Button { browser.activePage?.web.goBack() } label: { Image(systemName: "chevron.backward").target(40) }
                    .disabled(browser.activePage?.canGoBack != true).accessibilityLabel("Back")
                Button { browser.activePage?.web.goForward() } label: { Image(systemName: "chevron.forward").target(40) }
                    .disabled(browser.activePage?.canGoForward != true).accessibilityLabel("Forward")
                Button { browser.activePage.map { $0.loading ? $0.web.stopLoading() : $0.reload() } } label: {
                    Image(systemName: browser.activePage?.loading == true ? "xmark" : "arrow.clockwise").contentTransition(.symbolEffect(.replace)).target(40)
                }
                .disabled(browser.activePage == nil).accessibilityLabel(browser.activePage?.loading == true ? "Stop" : "Reload")
            }
            .font(.system(size: 16, weight: .medium)).padding(.horizontal, 6)
            Button { browser.commandBar = browser.activeTab == nil ? .newTab : .thisTab } label: {
                SiteName().font(.subheadline).frame(maxWidth: .infinity, minHeight: 42).padding(.horizontal, 12)
                    .background(look.pressed, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
            }
            .contextMenu { PageMenu() }.padding(.horizontal, 12)
            SpacePager(height: nil)
            SyncNotice()
            SpaceSwitcher().frame(height: 52).padding(.bottom, 4)
        }
        .foregroundStyle(look.text).buttonStyle(.press)
        .accessibilityElement(children: .contain)
    }
}
#endif
