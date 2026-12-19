#if canImport(UIKit)
import SwiftUI
import UniformTypeIdentifiers
import ValerieCore

/// The space's tabs, pulled out from the bar: from the bottom, or from the side when that's where the bar is. The sheet
/// is only as tall as what's in it, and stays under your finger the whole way.
struct Drawer: View {
    // Handed in: read here, SwiftUI can draw the old value when a tab switch changes it too, and never ask again.
    var open: Bool
    var pull: CGFloat?
    var edge: StageLayout.Edge
    var safe: StageLayout.Insets
    var size: CGSize
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.layoutDirection) private var direction
    @State private var listHeight: CGFloat = 260
    @State private var ready = false

    private static let footer: CGFloat = 60
    private static let grip: CGFloat = 22
    private var side: Bool { edge != .bottom }
    private var bottom: CGFloat { max(safe.bottom - 10, 6) }
    private var most: CGFloat { (size.height - safe.top) * 0.86 - Self.footer - Self.grip - bottom }
    private var shown: CGFloat { min(max(listHeight, 160), most) }

    /// How tall the sheet is when it's open, or how wide at the side.
    private var extent: CGFloat {
        side ? min(420, size.width - 44) : Self.grip + shown + (browser.sync.status == .locked ? 44 : 0) + Self.footer + bottom
    }

    var body: some View {
        let shows = open || pull != nil, extent = extent
        let visible = pull ?? (open ? extent : 0), part = min(1, max(0, visible / extent))
        ZStack {
            Color.black.opacity((look.light ? 0.22 : 0.42) * part).allowsHitTesting(false).accessibilityHidden(true)
            if open {
                // Gone at once: fading away, it would still catch a finger that's already back on the bar.
                Color.clear.contentShape(Rectangle()).onTapGesture { browser.showTabs(false) }
                    .accessibilityLabel("Close").accessibilityAddTraits(.isButton).accessibilityIdentifier("close-tabs")
                    .transition(.identity)
            }
            if ready || shows {
                let over = visible > extent ? min(40, (visible - extent) * 0.15) : 0
                PulledOut(edge: edge, by: shows ? visible : nil, over: over) {
                    panel.allowsHitTesting(shows).accessibilityHidden(!open)
                }
            }
        }
        .onChange(of: extent, initial: true) { browser.drawerExtent = extent }
        .task {
            // Built just after launch, so the first pull has the real thing under it.
            try? await Task.sleep(for: .seconds(0.4))
            ready = true
        }
    }

    private var panel: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: edge == .leading ? 0 : 28, bottomLeadingRadius: edge == .trailing ? 28 : 0,
                                           bottomTrailingRadius: edge == .leading ? 28 : 0, topTrailingRadius: edge == .trailing ? 0 : 28, style: .continuous)
        // At the side, the bar stays where it is and the panel grows out of it.
        let strip = side ? StageLayout.barThickness + 2 * StageLayout.gap : 0
        return VStack(spacing: 0) {
            if !side { Color.clear.frame(height: Self.grip) }
            // The lists keep one size and only show as much as they fill: their height depends on their own frame.
            SpacePager(height: side ? nil : $listHeight).frame(height: side ? nil : most)
                .frame(height: side ? nil : shown, alignment: .top).clipped().contentShape(Rectangle())
            SyncNotice()
            SpaceSwitcher().frame(height: Self.footer)
        }
        .padding(.top, side ? max(safe.top, 10) : 0).padding(.bottom, bottom)
        .padding(edge == .leading ? .leading : .trailing, strip + (side ? (edge == .leading ? safe.leading : safe.trailing) : 0))
        .frame(width: side ? extent : min(size.width, 560), height: side ? size.height : nil)
        .overlay(alignment: !side ? .top : edge == .leading ? .trailing : .leading) { grip }
        .background {
            // Runs on past the edge of the screen, for when it's pulled a little too far.
            Backdrop().clipShape(shape).overlay(shape.stroke(look.light ? Color.white.opacity(0.6) : .white.opacity(0.1), lineWidth: 0.75))
                .padding(!side ? .bottom : edge == .leading ? .leading : .trailing, -44)
        }
        .shadow(color: .black.opacity(look.light ? 0.16 : 0.4), radius: 30, y: -4)
        .accessibilityElement(children: .contain).accessibilityIdentifier("sheet").accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { browser.showTabs(false) }
    }

    /// Only the grip moves the sheet, so dragging a tab or scrolling the list never closes it by accident.
    private var grip: some View {
        Capsule().fill(look.text.opacity(0.24)).frame(width: side ? 5 : 36, height: side ? 36 : 5)
            .padding(side ? .horizontal : .vertical, 8)
            .frame(maxWidth: side ? 20 : .infinity, maxHeight: side ? 120 : 44, alignment: side ? .center : .top)
            .contentShape(Rectangle()).gesture(pulling).accessibilityHidden(true)
    }

    private var pulling: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { browser.drawerPull = extent - outwards($0.translation) }
            .onEnded { browser.releaseDrawer(speed: -outwards($0.velocity)) }
    }

    private func outwards(_ s: CGSize) -> CGFloat {
        guard side else { return s.height }
        return (edge == .trailing) == (direction == .leftToRight) ? s.width : -s.width
    }
}

/// Puts the sheet so that `by` points of it show, measured from its own size in the same pass, so it can't be caught
/// half out when the list in it grows. Nil: all the way out, shadow included.
private struct PulledOut: Layout {
    var edge: StageLayout.Edge
    var by: CGFloat?
    var over: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in r: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for v in subviews {
            let s = v.sizeThatFits(proposal), whole = edge == .bottom ? s.height : s.width
            let out = by.map { min($0, whole) + over } ?? -44
            let at = switch edge {
            case .bottom: CGPoint(x: r.midX - s.width / 2, y: r.maxY - out)
            case .leading: CGPoint(x: r.minX - s.width + out, y: r.minY)
            case .trailing: CGPoint(x: r.maxX - out, y: r.minY)
            }
            v.place(at: at, proposal: ProposedViewSize(s))
        }
    }
}

/// The row of spaces, with a new tab at the end. Tap to go, drag tabs onto them, drag them into your own order.
struct SpaceSwitcher: View {
    /// In the sheet, settings sit here too; the sidebar has them at the top.
    var settings = true
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var moving: Int?
    @State private var over: Int?
    @State private var timer = HoverTimer()

    var body: some View {
        HStack(spacing: 2) {
            if settings { SettingsButton() }
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 2) {
                        ForEach(Array(browser.state.spaces.enumerated()), id: \.element.key) { i, s in icon(i, s) }
                        if !browser.state.spaces.contains(where: { $0.kind == .private }) {
                            Button { browser.startPrivate() } label: { Image(systemName: "eye.slash").font(.system(size: 14, weight: .medium)).opacity(0.75).target() }
                                .accessibilityLabel("Private tabs")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal).modifier(Centred())
                .onAppear { reader.scrollTo(browser.space.key) }
                // Also when it gets wider or narrower, as when an iPhone Duo unfolds.
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { _ in reader.scrollTo(browser.space.key) }
                .onChange(of: browser.state.activeSpace) { withAnimation { reader.scrollTo(browser.space.key) } }
            }
            Button {
                browser.home()
                browser.commandBar = .newTab
                browser.showTabs(false)
            } label: { Image(systemName: "plus").font(.system(size: 19, weight: .semibold)).target() }
                .accessibilityLabel("New tab")
        }
        .foregroundStyle(look.text).buttonStyle(.press).padding(.horizontal, settings ? 10 : 4)
    }

    @ViewBuilder private func icon(_ i: Int, _ s: Space) -> some View {
        let here = i == browser.state.activeSpace, count = browser.state.spaces.count { $0.kind != .private }
        Button { browser.go(toSpace: i) } label: {
            SpaceIcon(icon: browser.icon(at: i), name: s.name, size: 17)
                .foregroundStyle(here ? look.accentText : look.dim)
                .frame(width: 38, height: 38)
                .background(here ? look.active : .clear, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay { if over == i { RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(look.accentText, lineWidth: 2) } }
                .scaleEffect(over == i ? 1.12 : 1)
                .target()
        }
        .accessibilityLabel(Text(verbatim: s.name)).accessibilityAddTraits(here ? .isSelected : [])
        .contextMenu {
            if s.kind == .private {
                Button("Close Private Tabs", systemImage: "xmark", role: .destructive) { browser.endPrivate() }
            } else {
                if i > 0 { Button("Move Earlier", systemImage: "arrow.backward") { shift(i, -1) } }
                if i < count - 1 { Button("Move Later", systemImage: "arrow.forward") { shift(i, 1) } }
            }
        }
        .onDrag {
            moving = i
            let p = NSItemProvider()
            p.registerDataRepresentation(forTypeIdentifier: UTType.valerieSpace.identifier, visibility: .ownProcess) { done in
                done(Data(), nil)
                return nil
            }
            return p
        }
        .onDrop(of: SpaceDrop.types, delegate: SpaceDrop(index: i, browser: browser, timer: timer, moving: $moving, over: $over))
    }

    private func shift(_ i: Int, _ by: Int) { withAnimation(Motion.move) { browser.edit { $0.moveSpace(from: i, to: i + by) } } }
}

/// A few spaces sit in the middle; more than fit start from the first.
private struct Centred: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18, *) { content.defaultScrollAnchor(.center, for: .alignment) } else { content }
    }
}

extension Space {
    var key: String { "\(kind.rawValue) \(name)" }
}

struct SettingsButton: View {
    @Environment(Browser.self) private var browser
    var body: some View {
        Button { browser.sheet = .settings } label: { Image(systemName: "gearshape").font(.system(size: 17, weight: .medium)).target() }
            .accessibilityLabel("Settings")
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
    /// Room at the end of the last row for the button that hides the sidebar, and what's below that button.
    var button: CGFloat
    var below: CGFloat
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 0) {
                SettingsButton()
                Spacer()
                Button { browser.activePage?.web.goBack() } label: { Image(systemName: "chevron.backward").target() }
                    .disabled(browser.activePage?.canGoBack != true).accessibilityLabel("Back")
                Button { browser.activePage?.web.goForward() } label: { Image(systemName: "chevron.forward").target() }
                    .disabled(browser.activePage?.canGoForward != true).accessibilityLabel("Forward")
                Button { browser.activePage.map { $0.loading ? $0.web.stopLoading() : $0.reload() } } label: {
                    Image(systemName: browser.activePage?.loading == true ? "xmark" : "arrow.clockwise").contentTransition(.symbolEffect(.replace)).target()
                }
                .disabled(browser.activePage == nil).accessibilityLabel(browser.activePage?.loading == true ? "Stop" : "Reload")
            }
            .font(.system(size: 16, weight: .medium)).padding(.horizontal, 6)
            Button { browser.commandBar = browser.activeTab == nil ? .newTab : .thisTab } label: {
                SiteName().font(.subheadline).frame(maxWidth: .infinity, minHeight: 44).padding(.horizontal, 12)
                    .background(look.pressed, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(Rectangle())
            }
            .contextMenu { PageMenu() }.padding(.horizontal, 12)
            SpacePager(height: nil)
            SyncNotice()
            SpaceSwitcher(settings: false).frame(height: StageLayout.barThickness).padding(.leading, button).padding(.bottom, below)
        }
        .foregroundStyle(look.text).buttonStyle(.press)
        .accessibilityElement(children: .contain).accessibilityIdentifier("sidebar")
    }
}

/// Hides and shows the sidebar, from the same corner either way.
struct SidebarToggle: View {
    var shown: Bool
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        Button { browser.toggleSidebar() } label: {
            Image(systemName: "sidebar.leading").font(.system(size: 18, weight: .semibold)).foregroundStyle(look.text)
                .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Circle())
        }
        .buttonStyle(.press)
        .background { if !shown { Color.clear.glass(Circle(), look: look).transition(.opacity) } }
        .accessibilityLabel(shown ? "Hide sidebar" : "Show sidebar").accessibilityIdentifier("sidebar-button")
    }
}
#endif
