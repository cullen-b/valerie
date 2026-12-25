#if canImport(UIKit)
import SwiftUI
import UniformTypeIdentifiers
import ValerieCore

/// The space's tabs, pulled out from the controls: from the bottom, or from the side when that's where they are and you want it so. The sheet
/// is only as tall as what's in it, and stays under your finger the whole way.
struct Drawer: View {
    // Handed in: read here, SwiftUI can draw the old value when a tab switch changes it too, and never ask again.
    var open: Bool
    var pull: CGFloat?
    var layout: StageLayout
    var safe: StageLayout.Insets
    var size: CGSize
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.liquid) private var liquid
    @Environment(\.layoutDirection) private var direction
    @State private var listHeight: CGFloat = 260
    @State private var ready = false

    private static let footer: CGFloat = 60
    private static let grip: CGFloat = 22
    private var edge: StageLayout.Edge { browser.config.mobile.tabListFromBottom ? .bottom : layout.barEdge }
    /// What the bottom sheet leaves free at the sides: it comes up next to an iPhone Duo's clock and camera, never under them.
    private var sides: StageLayout.Insets { side ? .init() : layout.sheet }
    private var side: Bool { edge != .bottom }
    private var bottom: CGFloat { max(safe.bottom - 10, 6) }
    /// A low, wide window needs nearly all of its height for the tabs; there's room at the sides to tap the list away.
    private var tallest: CGFloat { size.width > size.height ? size.height - max(safe.top + 14, 64) : min((size.height - safe.top) * 0.86, size.height - sides.top) }
    private var most: CGFloat { tallest - Self.footer - Self.grip - bottom }
    private var shown: CGFloat { min(max(listHeight, 160), most) }

    /// How tall the sheet is when it's open, or how wide at the side.
    private var extent: CGFloat {
        side ? min(340 + layout.strip, size.width - 44) : Self.grip + shown + (browser.sync.asksPassphrase ? 44 : 0) + Self.footer + bottom
    }

    var body: some View {
        let shows = open || pull != nil, extent = extent
        let visible = pull ?? (open ? extent : 0), part = min(1, max(0, visible / extent))
        ZStack {
            Color.black.opacity((look.light ? 0.22 : 0.42) * (liquid ? 0.4 : 1) * part).allowsHitTesting(false).accessibilityHidden(true)
            if open {
                // Gone at once: fading away, it would still catch a finger that's already back on the bar.
                Color.clear.contentShape(Rectangle()).onTapGesture { browser.showTabs(false) }
                    .accessibilityLabel("Close").accessibilityAddTraits(.isButton).accessibilityIdentifier("close-tabs")
                    // A tab you carry past the list lands on the page behind this, beside the one that's there.
                    .allowsHitTesting(browser.dragging == nil)
                    .transition(.identity)
            }
            if ready || shows {
                let over = visible > extent ? min(40, (visible - extent) * 0.15) : 0
                PulledOut(edge: edge, by: shows ? visible : nil, over: over) {
                    panel.allowsHitTesting(shows).accessibilityHidden(!open)
                }
                .padding(.leading, sides.leading).padding(.trailing, sides.trailing)
            }
        }
        .onChange(of: extent, initial: true) { browser.drawerExtent = extent }
        .onChange(of: edge, initial: true) { browser.drawerEdge = edge }
        .task {
            // Built just after launch, so the first pull has the real thing under it.
            try? await Task.sleep(for: .seconds(0.4))
            ready = true
        }
    }

    private var panel: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: edge == .leading ? 0 : 28, bottomLeadingRadius: edge == .trailing ? 28 : 0,
                                           bottomTrailingRadius: edge == .leading ? 28 : 0, topTrailingRadius: edge == .trailing ? 0 : 28, style: .continuous)
        return VStack(spacing: 0) {
            if side { StripHeader().padding(.bottom, 4) } else { Color.clear.frame(height: Self.grip) }
            // The lists keep one size and only show as much as they fill: their height depends on their own frame.
            SpacePager(height: side ? nil : $listHeight).frame(height: side ? nil : most)
                .frame(height: side ? nil : shown, alignment: .top).clipped().contentShape(Rectangle()).tourSpot(.list, open)
            SyncNotice()
            if !side {
                // Where the bar was, and it swipes the same: along for spaces, back down to close the list.
                SpaceSwitcher().frame(height: Self.footer).contentShape(Rectangle()).modifier(BarSwipes(edge: .bottom))
            } else if !StripPlan(height: layout.bar?.height ?? 0, browser).allSpaces {
                SpaceSwitcher(settings: false).frame(height: Self.footer).contentShape(Rectangle()).modifier(BarSwipes(edge: .bottom, pulls: .nothing))
            }
        }
        .padding(.top, side ? max(safe.top, 10) : 0).padding(.bottom, bottom)
        .padding(edge == .leading ? .leading : .trailing, side ? layout.strip : 0)
        .frame(width: side ? extent : min(size.width - sides.leading - sides.trailing, 560), height: side ? size.height : nil)
        .overlay(alignment: !side ? .top : edge == .leading ? .trailing : .leading) { grip }
        .background {
            // Runs on past the edge of the screen, for when it's pulled a little too far.
            PanelBack(shape: shape).overlay(shape.stroke(look.light ? Color.white.opacity(0.6) : .white.opacity(0.1), lineWidth: 0.75))
                .padding(!side ? .bottom : edge == .leading ? .leading : .trailing, -44)
        }
        .shadow(color: .black.opacity(look.light ? 0.16 : 0.4), radius: 30, y: -4)
        .accessibilityElement(children: .contain).accessibilityIdentifier("sheet").accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { browser.showTabs(false) }
    }

    /// Dragging a tab or scrolling the list never moves the sheet, except on from the top of the list.
    private var grip: some View {
        // At the side it's only drawn if you want it, but its place takes a finger either way.
        Capsule().fill(side && !browser.config.mobile.sideGrip ? .clear : look.text.opacity(0.24)).frame(width: side ? 5 : 36, height: side ? 36 : 5)
            .padding(side ? .horizontal : .vertical, 8)
            .frame(maxWidth: side ? 20 : .infinity, maxHeight: side ? 120 : 44, alignment: side ? .center : .top)
            .contentShape(GripShape(side: side, above: Self.grip)).gesture(pulling).accessibilityHidden(true)
            // It lies over the list's first line, which is a place to drop.
            .allowsHitTesting(browser.dragging == nil)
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

/// Where the grip takes a finger: a strip along the top and more below its middle, but not on the space's name, which you can hold.
private nonisolated struct GripShape: Shape {
    var side: Bool
    var above: CGFloat

    func path(in r: CGRect) -> Path {
        guard !side else { return Path(r) }
        var p = Path(CGRect(x: r.minX, y: r.minY, width: r.width, height: above))
        p.addRect(CGRect(x: r.midX - 60, y: r.minY + above, width: 120, height: r.height - above))
        return p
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

/// The row of spaces, with a new tab at the end. Tap to go, drag tabs onto them, drag them into your own order. Only a few show at
/// once, with the one you're in among them.
struct SpaceSwitcher: View {
    /// In the sheet, settings sit here too; the sidebar has them at the top.
    var settings = true
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var room: CGFloat = 0
    @State private var all: CGFloat = 0

    /// A narrow sidebar gives the place of the plus to the spaces: New Tab is in the list right above it.
    private var plus: Bool { settings || all == 0 || all - 54 >= CGFloat(browser.state.spaces.count) * 40 }

    /// As wide as makes the row end after a whole icon, never halfway through one.
    private func iconWidth(_ count: Int) -> CGFloat {
        let fit = max(1, (room / 40).rounded(.down))
        return room > 0 ? min(46, room / min(fit, CGFloat(max(1, count)))) : 46
    }

    var body: some View {
        let count = browser.state.spaces.count, most = browser.config.mobile.spaceIcons, few = most > 0 && most < count
        let offers = browser.config.mobile.privateButton && !browser.state.spaces.contains { $0.kind == .private }, width = iconWidth(few ? most : count + (offers ? 1 : 0))
        HStack(spacing: 2) {
            if settings { SettingsButton() }
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        SpaceIcons(size: CGSize(width: width, height: 44))
                        if offers, !few { PrivateButton(width: width) }
                    }
                    .frame(maxWidth: .infinity)
                }
                // A swipe here changes space and the row follows. A full row scrolls by itself under a tab you carry; a short one would
                // only slip to the next space under your finger.
                .scrollDisabled(few || browser.dragging == nil)
                .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal).modifier(Centred())
                .frame(maxWidth: few ? width * CGFloat(most) : .infinity).accessibilityElement(children: .contain).accessibilityIdentifier("spaces")
                .frame(maxWidth: .infinity)
                .modifier(KeepsSpaceInView(reader: reader, anchor: few ? .center : nil))
                // Also when it gets wider or narrower, as when an iPhone Duo unfolds.
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { room = $0; reader.scrollTo(browser.space.key, anchor: few ? .center : nil) }
            }
            if offers, few { PrivateButton(width: 44) }
            if plus {
                Button {
                    browser.home()
                    browser.commandBar = .newTab
                    browser.showTabs(false)
                } label: { Image(systemName: "plus").font(.system(size: 19, weight: .semibold)).target() }
                    .accessibilityLabel("New tab").contextMenu { NewTabMenu() }
            }
        }
        .foregroundStyle(look.text).buttonStyle(.press).padding(.horizontal, settings ? 10 : plus ? 4 : 2)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { all = $0 }
    }
}

private struct PrivateButton: View {
    var width: CGFloat
    @Environment(Browser.self) private var browser
    var body: some View {
        Button { browser.startPrivate() } label: { Image(systemName: "eye.slash").font(.system(size: 14, weight: .medium)).opacity(0.75).target(width, 44) }
            .accessibilityLabel("Private tabs")
    }
}

/// Every space's icon, for a row or a column of them: tap to go, drag tabs onto them, drag them into your own order.
struct SpaceIcons: View {
    var size: CGSize
    /// How big the circle on the space you're in is.
    var mark: CGFloat = 38
    /// Tapping the space you're in goes to its start page.
    var goesHome = false
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var moving: Int?
    @State private var over: Int?
    @State private var timer = HoverTimer()

    var body: some View {
        ForEach(Array(browser.state.spaces.enumerated()), id: \.element.key) { i, s in icon(i, s) }
    }

    @ViewBuilder private func icon(_ i: Int, _ s: Space) -> some View {
        let here = i == browser.state.activeSpace, count = browser.state.spaces.count { $0.kind != .private }
        Button { if goesHome, here, browser.drawerOpen == false { browser.home() } else { browser.go(toSpace: i) } } label: {
            SpaceIcon(icon: browser.icon(at: i), name: s.name, size: 17)
                .foregroundStyle(here ? look.accentText : look.dim)
                .frame(width: mark, height: mark)
                .background(here ? look.active : .clear, in: Circle())
                .overlay { if over == i { Circle().strokeBorder(look.accentText, lineWidth: 2) } }
                .scaleEffect(over == i ? 1.12 : 1)
                .target(size.width, size.height)
        }
        .accessibilityLabel(Text(verbatim: s.name)).accessibilityAddTraits(here ? .isSelected : [])
        .contextMenu {
            if s.kind == .private {
                Button("Close Private Tabs", systemImage: "xmark", role: .destructive) { browser.endPrivate() }
            } else {
                if i > 0 { Button("Move Earlier", systemImage: "arrow.backward") { shift(i, -1) } }
                if i < count - 1 { Button("Move Later", systemImage: "arrow.forward") { shift(i, 1) } }
                ForEach(browser.menu(forSpace: i)) { m in Button(m.title, systemImage: m.symbol ?? "", role: m.destructive ? .destructive : nil, action: m.run) }
                ChangeThis("the space \(s.name): its icon, colors or look")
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

/// A row or a column of spaces' icons that follows the space you're in, but keeps still under a tab you carry.
struct KeepsSpaceInView: ViewModifier {
    var reader: ScrollViewProxy
    var anchor: UnitPoint?
    @Environment(Browser.self) private var browser

    func body(content: Content) -> some View {
        content
            .onAppear { show() }
            .onChange(of: browser.state.activeSpace) { if !browser.overSpaces { withAnimation { show() } } }
            // A moment later, because going from one icon to the next leaves the first one too.
            .task(id: browser.overSpaces) {
                guard !browser.overSpaces, (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
                withAnimation { show() }
            }
    }

    private func show() { reader.scrollTo(browser.space.key, anchor: anchor) }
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

/// What heads the tabs when the controls stand at the side: the address, and what has no place among the controls.
struct StripHeader: View {
    /// What the list below leaves free at its sides.
    var sides = StageLayout.Insets(leading: 12, trailing: 12)
    var showSettings = true
    @Environment(Browser.self) private var browser

    var body: some View {
        HStack(spacing: 0) {
            if showSettings { SettingsButton() }
            AddressButton()
            if browser.config.mobile.privateButton, !browser.state.spaces.contains(where: { $0.kind == .private }) {
                PrivateButton(width: 44)
            } else {
                Color.clear.frame(width: sides.trailing, height: 1)
            }
        }
        .buttonStyle(.press).padding(.leading, showSettings ? max(0, sides.leading - 8) : sides.leading)
    }
}

/// The site on screen; tap it to go somewhere else.
struct AddressButton: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        Button { browser.askAddress() } label: {
            SiteName().font(.subheadline).minimumScaleFactor(0.8).frame(maxWidth: .infinity, minHeight: 44).padding(.horizontal, 12)
                .background(look.pressed, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("search-sidebar").contextMenu { PageMenu() }
        .modifier(PinDrop())
    }
}

/// One line, only when sync needs you.
struct SyncNotice: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        if browser.sync.asksPassphrase {
            Button { browser.sheet = .sync } label: {
                Label(browser.sync.status == .locked ? "Enter your sync passphrase" : "Choose a sync passphrase", systemImage: "key").font(.footnote.weight(.semibold)).foregroundStyle(look.accentText)
                    .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.press)
        }
    }
}

/// The sidebar beside the page when there's room: the desktop's, with touch-sized rows. On an iPhone Duo the controls are
/// in the strip next to it, so here it's the address and the tabs.
struct Sidebar: View {
    var layout: StageLayout
    var size: CGSize
    var safe: StageLayout.Insets
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let _ = SlideMeter.note("sidebar")
        let strip = layout.barEdge != .bottom, below = layout.toggle.map { size.height - $0.maxY } ?? max(4, safe.bottom - 12)
        // Room at the end of the last row for the button that hides the sidebar.
        let button = layout.toggle == nil ? 4 : StageLayout.gap + StageLayout.barThickness
        VStack(spacing: 4) {
            if strip { StripHeader(sides: layout.rows, showSettings: browser.config.mobile.stripSearchButton || !StripPlan(height: layout.bar?.height ?? 0, browser).newTab) } else if let n = layout.besideClock { clockHeader(n) } else { header }
            SpacePager(height: nil, sides: layout.rows).tourSpot(.list, layout.sidebarShows)
            SyncNotice()
            if !strip || !StripPlan(height: layout.bar?.height ?? 0, browser).allSpaces {
                SpaceSwitcher(settings: false).frame(height: StageLayout.barThickness).tourSpot(.spaces, layout.sidebarShows).contentShape(Rectangle()).modifier(BarSwipes(edge: .bottom, pulls: .nothing))
                    .padding(layout.sidebarEdge == .leading ? .leading : .trailing, button)
                    .padding(.bottom, below)
            }
        }
        .foregroundStyle(look.text).buttonStyle(.press)
        .accessibilityElement(children: .contain).accessibilityIdentifier("sidebar")
    }

    /// The top of the sidebar on an open iPhone Duo: the system's clock has one end of the first row, and as many of back, forward
    /// and reload as fit stand next to it. What doesn't fit goes a row lower, never under the clock.
    @ViewBuilder private func clockHeader(_ beside: Int) -> some View {
        let m = StageLayout.margin, takes = layout.clockTakes
        HStack(spacing: 0) {
            turns(layout.clockButton)
            if beside != 2 { reload(layout.clockButton) }
            Spacer(minLength: 0)
        }
        .padding(.leading, takes.leading > 0 ? takes.leading : m).padding(.trailing, takes.trailing)
        .frame(height: StageLayout.button).padding(.bottom, beside == 0 ? 0 : 4)
        HStack(spacing: 0) {
            AddressButton().padding(.leading, 12).padding(.trailing, 2).tourSpot(.search, layout.sidebarShows)
            if beside == 2 { reload() }
            save
            SettingsButton()
        }
        .padding(.trailing, m)
    }

    private var saves: Bool { browser.activePage != nil && browser.config.mobile.sidebarSaveButton }

    @ViewBuilder private var save: some View { if saves { SaveButton(width: 44, height: 44).tourSpot(.save, layout.sidebarShows) } }

    @ViewBuilder private var header: some View {
        HStack(spacing: 0) {
            SettingsButton()
            Spacer()
            steps
            save
        }
        .padding(.horizontal, 6)
        AddressButton().padding(.horizontal, 12).tourSpot(.search, layout.sidebarShows)
    }

    private var steps: some View {
        HStack(spacing: 0) {
            turns()
            reload()
        }
    }

    private func turns(_ width: CGFloat = StageLayout.button) -> some View {
        let page = browser.activePage
        return HStack(spacing: 0) {
            Button { page?.stepBack() } label: { Image(systemName: "chevron.backward").opacity(page?.canStepBack == true ? 1 : 0.32).target(width) }
                .disabled(page?.canStepBack != true).accessibilityLabel("Back")
            Button { page?.web.goForward() } label: { Image(systemName: "chevron.forward").opacity(page?.canGoForward == true ? 1 : 0.32).target(width) }
                .disabled(page?.canGoForward != true).accessibilityLabel("Forward")
        }
        .font(.system(size: 16, weight: .medium))
    }

    private func reload(_ width: CGFloat = StageLayout.button) -> some View {
        let page = browser.activePage
        return Button { page.map { $0.loading ? $0.web.stopLoading() : $0.reload() } } label: {
            Image(systemName: page?.loading == true ? "xmark" : "arrow.clockwise").contentTransition(.symbolEffect(.replace)).opacity(page == nil ? 0.32 : 1).target(width)
        }
        .font(.system(size: 16, weight: .medium))
        .disabled(page == nil).accessibilityLabel(page?.loading == true ? "Stop" : "Reload")
    }
}

/// Hides and shows the sidebar, from the same place either way.
struct SidebarToggle: View {
    var shown: Bool
    var edge: StageLayout.Edge
    /// Stands by itself over the page, so it brings its own background.
    var floats = false
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        Button { browser.toggleSidebar() } label: {
            Image(systemName: edge == .leading ? "sidebar.leading" : "sidebar.trailing").font(.system(size: 18, weight: .semibold)).foregroundStyle(look.text)
                .frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Circle())
        }
        .buttonStyle(.press)
        .background { ZStack { if floats, !shown { Color.clear.glass(Circle(), look: look).transition(.opacity) } }.animation(Motion.fade, value: shown) }
        .accessibilityLabel(shown ? "Hide sidebar" : "Show sidebar").accessibilityIdentifier("sidebar-button")
    }
}
#endif
