#if canImport(UIKit)
import QuickLook
import SwiftUI
import ValerieCore

public struct RootView: View {
    @State private var browser: Browser
    @Environment(\.scenePhase) private var phase
    /// Light or dark for the clock and the battery while a page is under them; nil when Valerie's own background is.
    @State private var clock: ColorScheme?
    @State private var clockHidden = false

    public init(_ browser: Browser) { _browser = State(initialValue: browser) }

    public var body: some View {
        @Bindable var browser = browser
        let look = browser.look
        WindowReader { window in
            // Built after the first run, so that nothing behind it can be reached, by VoiceOver either.
            if browser.device.welcomed { Stage(window: window, clock: $clock, clockHidden: $clockHidden).transition(.identity) } else { Color.clear }
        }
        .modifier(ClockPlace(mobile: browser.config.mobile, wide: browser.shape == "wide")).statusBarHidden(clockHidden && !browser.gridOpen)
        .ignoresSafeArea(.keyboard)
        .background { OtherKeys() }
        .background { HandsOff(browser: browser).allowsHitTesting(false).accessibilityHidden(true) }
        .background { OwnGestures(browser: browser).allowsHitTesting(false).accessibilityHidden(true) }
        .background { SecondTap(browser: browser).allowsHitTesting(false).accessibilityHidden(true) }
        .tour(browser)
        .overlay { LoginLayer() }
        .overlay { AgentCard() }
        .overlay { TabGridLayer() }
        .overlay { CommandBarLayer() }
        .modifier(ForgetQuestion())
        .overlay { PrivateCover(browser: browser) }
        .modifier(Translates(browser: browser))
        .overlay { if !browser.device.welcomed { Welcome().transition(.opacity) } }
        .environment(browser)
        .environment(\.look, look)
        .environment(\.liquid, browser.liquid)
        .environment(\.colorScheme, look.scheme)
        .tint(look.tint)
        // Only the clock and the battery follow this: they can stand on the page.
        .preferredColorScheme(browser.gridOpen ? look.scheme : clock ?? look.scheme)
        .fullScreenCover(isPresented: Binding(get: { browser.sheet == .reader && browser.readerCovers }, set: { if !$0, browser.sheet == .reader { browser.sheet = nil } })) {
            ReaderSheet().modifier(NoStrip()).background(Backdrop().ignoresSafeArea()).environment(browser).environment(\.look, look).tint(look.accentText).preferredColorScheme(look.scheme)
        }
        .sheet(item: Binding(get: { browser.sheet == .reader && browser.readerCovers ? nil : browser.sheet }, set: { browser.sheet = $0 })) { sheet in
            Group {
                switch sheet {
                case .settings: SettingsView()
                case .spaceColors: SpaceColorsSheet()
                case .space: SpaceSheet()
                case .downloads: DownloadsSheet()
                case .sync: SyncSetup()
                case .scanner: CodeScanner()
                case .voice: VoiceSearch()
                case .defaultBrowser: DefaultBrowserSheet()
                case .customize: CustomizeSheet()
                case .filter: FilterSheet()
                case .compare: CompareSheet()
                case .askPage: PageChatSheet()
                case .pageTools: PageToolsSheet()
                case .reader: ReaderSheet()
                case .readingList: ListSheet { ReadingListView() }
                case .sendTab: SendTabSheet()
                case .watching: WatchSheet()
                case .history: ListSheet { HistoryView() }
                case .passwords: ListSheet { PasswordsView() }
                case .extensions: ListSheet { ExtensionsView(showsButtons: true) }
                case .report: ReportSheet()
                case .usage: ListSheet { UsageNumbersView() }
                case .importing: ListSheet { ImportView(given: browser.handedOver, givenID: browser.handedOverID).id(browser.handedOverID) }
                }
            }
            .modifier(SpaceQuestions(inSheet: true))
            .environment(browser).environment(\.look, look).tint(look.accentText)
            .preferredColorScheme(browser.coloring == nil ? look.scheme : browser.coloredSpace.map { browser.theme(at: $0).scheme } ?? look.scheme)
        }
        .modifier(SpaceQuestions(inSheet: false)).environment(browser)
        .quickLookPreview($browser.preview)
        .alert("Rename", isPresented: Binding(get: { browser.renaming != nil }, set: { if !$0 { browser.renaming = nil } }), presenting: browser.renaming) { id in
            RenameFields(browser: browser, id: id)
        }
        .onChange(of: phase) { _, now in
            if now == .active { browser.becameActive() } else if now == .background {
                browser.away = true
                browser.lockPrivate()
                browser.lockSpaces()
                browser.logins.lock()
                browser.logins.picking = nil
            }
        }
        .onOpenURL { browser.openFromOutside($0) }
        .modifier(TakesExports()).environment(browser)
        .onAppear {
            LaunchClock.firstFrame()
            browser.cameOnScreen()
            // The app can start in front already, and then `phase` never changes to active.
            browser.agents.cameBack()
            browser.autofill.refresh(browser)
            if phase == .active { browser.tellCame(); browser.tellNews() }
        }
    }
}

private struct RenameFields: View {
    var browser: Browser
    var id: TabID
    @State private var name = ""
    var body: some View {
        TextField("Name", text: $name)
            .onAppear { name = browser.state.folderName(id) ?? browser.state.tabs[id]?.displayTitle ?? "" }
        Button("Cancel", role: .cancel) {}
        Button("Save") { browser.edit { $0.rename(id, to: name) } }
    }
}

/// How long the launch took, from the process starting to the first frame with the last page's picture.
enum LaunchClock {
    private static var done = false

    static func firstFrame() {
        guard !done else { return }
        done = true
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return }
        let t = info.kp_proc.p_starttime, start = Double(t.tv_sec) + Double(t.tv_usec) / 1e6
        Log.line("speed", "launch to first frame \(Int((Date().timeIntervalSince1970 - start) * 1000)) ms")
    }
}

/// The clock and the buttons at the top, so that what's shown has the whole width of an open iPhone Duo.
private struct NoStrip: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) { content.toolbarVerticalBehavior(.disabled) } else { content }
    }
}

/// On an open iPhone Duo, asks for the clock in the window's top row instead of in a strip of its own, so a page has the whole width.
/// Held sideways it keeps the strip, for Valerie's controls, and the page gets the whole height. Other devices ignore this, and a closed Duo
/// would only lose room at the top.
private struct ClockPlace: ViewModifier {
    var mobile: MobileConfig
    var wide: Bool
    @Environment(\.horizontalSizeClass) private var width

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.toolbarVerticalBehavior(width == .regular && mobile.clockInSidebar && mobile.bar != .beside && !(wide && mobile.unfoldedAtTheSide) ? .disabled : .automatic)
        } else {
            content
        }
    }
}

/// Turns what the system says about the window into a `StageLayout.Window`.
private struct WindowReader<Content: View>: View {
    @ViewBuilder var content: (StageLayout.Window) -> Content
    @Environment(Browser.self) private var browser: Browser?
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        if #available(iOS 27.1, *) {
            FoldAware(regular: width == .regular, content: content)
        } else {
            GeometryReader { g in content(StageLayout.Window(g, regular: width == .regular)) }
        }
    }
}

@available(iOS 27.1, *)
private struct FoldAware<Content: View>: View {
    var regular: Bool
    var content: (StageLayout.Window) -> Content
    @Environment(\.toolbarVerticalEdge) private var edge
    @State private var strip: CGRect?
    /// Where the system lets a bar stand along the top: clear of the clock.
    @State private var row: CGRect?

    var body: some View {
        GeometryReader { g in
            var w = StageLayout.Window(g, regular: regular)
            let _ = {
                // Region frames start below the safe area, like everything GeometryReader measures.
                let move = { (r: CGRect) in r.offsetBy(dx: g.safeAreaInsets.leading, dy: g.safeAreaInsets.top) }
                w.barEdge = edge.map { $0 == .leading ? .leading : .trailing } ?? .bottom
                w.fold = g.reservedRegions(kind: .division).first(where: \.isActive).map { move($0.frame) }
                w.strip = edge == nil ? nil : strip
                w.clock = edge == nil && regular ? clock(w) : nil
                w.covered = g.reservedRegions(kind: .occlusion).filter(\.isActive).map { move($0.frame) }
            }()
            content(w).background {
                Group {
                    if let edge {
                        BarRoom(edge: edge == .leading ? .leading : .trailing, extent: StageLayout.barThickness) { if strip != $0 { strip = $0 } }
                    } else if regular {
                        BarRoom(edge: .top, extent: StageLayout.button) { if row != $0 { row = $0 } }
                    }
                }
                .ignoresSafeArea().accessibilityHidden(true)
            }
        }
    }

    /// Only an open iPhone Duo keeps this much room for the clock. The part of the row that isn't free for a bar is the clock's;
    /// if the system only offers the space below the row (it does with some live activities), all of the row is.
    private func clock(_ w: StageLayout.Window) -> CGRect? {
        guard w.safe.top > 40 else { return nil }
        let all = CGRect(x: 0, y: 0, width: w.size.width, height: w.safe.top)
        guard let row, row.minY < w.safe.top - 20 else { return all }
        if w.size.width - row.maxX > 40 { return CGRect(x: row.maxX, y: row.minY, width: w.size.width - row.maxX, height: row.height) }
        return row.minX > 40 ? CGRect(x: 0, y: row.minY, width: row.minX, height: row.height) : all
    }
}

/// Asks the system where bars of our thickness may stand at the side: clear of the clock and the camera.
@available(iOS 27.1, *)
private struct BarRoom: UIViewRepresentable {
    var edge: NSDirectionalRectEdge
    var extent: CGFloat
    var found: (CGRect) -> Void

    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ v: Probe, context: Context) {
        v.found = found
        guard v.edge != edge else { return }
        v.edge = edge
        v.guide = v.layoutGuide(for: .bar(onEdge: edge, extent: extent))
        v.setNeedsLayout()
    }

    final class Probe: UIView {
        var found: (CGRect) -> Void = { _ in }
        var edge: NSDirectionalRectEdge?
        var guide: UILayoutGuide?

        override func layoutSubviews() {
            super.layoutSubviews()
            guard var r = guide?.layoutFrame, r.width > 0, r.height > 0 else { return }
            if effectiveUserInterfaceLayoutDirection == .rightToLeft { r.origin.x = bounds.width - r.maxX }
            Task { [found] in found(r) }
        }
    }
}

extension StageLayout.Window {
    init(_ g: GeometryProxy, regular: Bool) {
        let s = g.safeAreaInsets
        self.init(size: CGSize(width: g.size.width + s.leading + s.trailing, height: g.size.height + s.top + s.bottom),
                  safe: .init(top: s.top, leading: s.leading, bottom: s.bottom, trailing: s.trailing), regular: regular)
    }
}

extension View {
    /// Places a view in a rectangle measured from the leading edge, so right-to-left languages mirror by themselves.
    func placed(_ r: CGRect, in size: CGSize) -> some View {
        frame(width: max(0, r.width), height: max(0, r.height))
            .padding(.top, r.minY)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .modifier(Slide(x: r.minX))
    }
}

/// The whole window: gradient, sidebar, page and bar. The same views serve every shape, so folding, rotating or resizing
/// moves them and never rebuilds a page.
private struct Stage: View {
    var window: StageLayout.Window
    @Binding var clock: ColorScheme?
    @Binding var clockHidden: Bool
    /// The floating clock's place while it shows, in a window of that size: hidden, it has none, and a page may have a button there.
    @State private var clockSpot: (plate: CGRect, size: CGSize)?
    @State private var buttonUnderClock = false
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.liquid) private var liquid
    @Environment(\.layoutDirection) private var direction
    @Environment(\.verticalSizeClass) private var tall

    /// What the window looks like apart from its size: only a change of this moves things by itself.
    private struct Arrangement: Equatable {
        var regular, folded: Bool
        var barEdge: StageLayout.Edge
    }

    var body: some View {
        let _ = SlideMeter.note("stage")
        var atSide = false
        let window = {
            var w = window
            // While it slides, everything stands where it is with the sidebar out, and `SidebarSlides` moves it.
            w.sidebar = browser.sidebarSlides || browser.sidebarShown ? 1 : 0
            (w.sliding, w.pulledByBar) = (browser.sidebarSlides, browser.barPulls)
            let m = browser.config.mobile
            w.curve = m.edgeToEdge ? SidebarShape.reach(m.sidebarCornerRadius) : 0
            w.barGap = m.barGap
            // Only an iPhone Duo has its own bars at the side: open, or closed.
            let duo = w.barEdge != .bottom
            atSide = duo && w.regular && w.size.width > w.size.height && m.unfoldedAtTheSide
            w.underClock = m.foldedFullScreen && !w.regular && (duo || clockHidden)
            w.underTopClock = m.unfoldedFullScreen && w.regular && !atSide && (w.clock != nil || clockHidden)
            if m.bar == .bottom, !atSide { w.barEdge = .bottom }
            // Half open, a sidebar would take one of the halves.
            w.hasSidebar = m.sidebar != .never || atSide && w.fold == nil
            (w.beside, w.edgeToEdge) = (m.bar == .beside, m.edgeToEdge)
            w.sidebarEdge = (browser.sidebarSide == .right) == (direction == .leftToRight) ? .trailing : .leading
            if atSide, m.sidebar == .never { w.sidebarEdge = w.barEdge }
            return w
        }()
        let l = StageLayout(window), size = window.size, arrangement = Arrangement(regular: window.regular, folded: window.fold != nil, barEdge: l.barEdge)
        let scheme = clockScheme(l), floats = window.clock != nil || l.underClock, side = atSide, atControls = side && l.sidebar != nil && l.sidebarEdge == l.barEdge ? l.sidebarEdge : nil
        let spot = (l.underClock || l.underTopClock) && browser.config.mobile.clockHidesForButtons && clockSpot?.size == size ? clockSpot?.plate : nil
        let slide = SidebarSlides(by: l.sidebarEdge == .leading ? -l.travel : l.travel)
        let pageSlide = SidebarSlides(by: slide.by, most: l.pageTravel)
        let away = hidden(l) || spot != nil && buttonUnderClock && !browser.drawerOpen && browser.commandBar == nil
        ZStack(alignment: .topLeading) {
            Backdrop()
            if liquid, l.sidebarShows, let page = browser.activePage, page.problem == nil {
                // The page ends at the sidebar, so its colour goes on under the glass.
                Color(page.tone).opacity(0.35).allowsHitTesting(false).accessibilityHidden(true)
            }
            PageStage(layout: l).tourSpot(.page)
                .placed(l.page, in: size).modifier(pageSlide)
            if l.underTopClock || l.underClock, browser.config.mobile.clockGlass != .off, let plate = l.clockPlate, let page = browser.activePage, page.problem == nil {
                ClockGlass(tone: page.tone, themed: browser.config.mobile.clockGlass == .theme).placed(plate, in: size).opacity(clockHidden ? 0 : 1)
                    .allowsHitTesting(false).accessibilityElement().accessibilityIdentifier("clock-plate").transition(.opacity)
            }
            ClockBand(height: l.inset.top, plain: l.sidebarShows && scheme != nil && scheme != browser.activePage?.scheme)
                .placed(CGRect(x: l.page.minX, y: 0, width: l.page.width, height: l.inset.top), in: size).modifier(pageSlide)
            if l.corners == .all, !l.sidebarShows {
                let shown = browser.visible.map { browser.page($0).web }
                let before = CGRect(x: 0, y: l.page.minY, width: l.page.minX, height: l.page.height)
                let after = CGRect(x: l.page.maxX, y: l.page.minY, width: size.width - l.page.maxX, height: l.page.height)
                PageEdge(page: shown.first).placed(before, in: size).accessibilityHidden(true)
                PageEdge(page: shown.last).placed(after, in: size).accessibilityHidden(true)
            }
            if let s = l.shade, s.width > 0, l.sidebarShows {
                // Over the page the sidebar slides in on, and into its corners.
                let radius = l.corners == .none ? min(browser.config.mobile.sidebarCornerRadius, s.width) : 0, reach = SidebarShape.reach(radius)
                let shape = SidebarShape(radius: radius, onRight: (l.sidebarEdge == .trailing) == (direction == .leftToRight))
                let place = CGRect(x: l.sidebarEdge == .leading ? s.minX : s.minX - reach, y: s.minY, width: s.width + reach, height: s.height)
                if liquid {
                    let past: CGFloat = 40
                    PanelBack(shape: SidebarShape(radius: radius, onRight: shape.onRight, past: past)).frame(width: place.width + past, height: place.height + 2 * past)
                        .modifier(Slide(x: l.sidebarEdge == .leading ? -past : 0)).offset(y: -past)
                        .frame(width: place.width, height: place.height, alignment: .topLeading)
                        .placed(place, in: size).modifier(slide).allowsHitTesting(false)
                } else {
                    // The window's own background again.
                    Backdrop().mask(alignment: .topLeading) { shape.placed(place, in: size).modifier(slide) }.allowsHitTesting(false)
                }
                if l.corners == .none, radius == 0 {
                    Rectangle().fill(look.line).placed(CGRect(x: l.sidebarEdge == .leading ? s.maxX - 0.5 : s.minX, y: 0, width: 0.5, height: size.height), in: size).modifier(slide)
                        .allowsHitTesting(false)
                }
            }
            if let s = l.sidebar {
                Sidebar(layout: l, size: size, safe: window.safe)
                    .placed(s, in: size).modifier(slide)
                    .opacity(l.sidebarShows ? 1 : 0).allowsHitTesting(l.sidebarShows).accessibilityHidden(!l.sidebarShows)
            }
            if let b = l.bar {
                Group {
                    if l.barEdge == .bottom { Bar() } else { Strip(layout: l, folded: window.fold != nil) }
                }
                .placed(b, in: size)
                .modifier(Away(hidden: hidden(l), by: size.height - b.minY + 12))
                .modifier(FadesForSidebar(fades: l.barEdge == .bottom && browser.listIsSidebar))
                .transition(.opacity.animation(Motion.fade))
                .zIndex(l.barEdge == .bottom ? 0 : 2)
            }
            if !l.sidebarShows, l.sidebar == nil || l.barEdge == .bottom && !browser.listIsSidebar {
                // Its own for each edge, so it never flies across when the bar moves.
                Drawer(open: browser.drawerOpen, pull: browser.drawerPull, layout: l, safe: window.safe, size: size).id(l.barEdge).zIndex(1).transition(.identity)
            }
            if let h = l.handle {
                if browser.config.mobile.sideGrip, l.sidebarShows || l.strip == 0 {
                    let w = l.sidebarShows ? h.width : 12
                    Capsule().fill(look.text.opacity(0.28)).frame(width: 4, height: 40).frame(width: w, height: h.height)
                        .placed(CGRect(x: l.sidebarEdge == .leading ? h.minX : h.maxX - w, y: h.minY, width: w, height: h.height), in: size).modifier(slide)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                SidebarPull(layout: l, browser: browser).frame(width: 1, height: 1).accessibilityHidden(true)
            }
            if let t = l.toggle {
                SidebarToggle(shown: browser.sidebarShown, edge: l.sidebarEdge, floats: true).tourSpot(.sidebarButton).placed(t, in: size)
                    .modifier(Away(hidden: !l.sidebarShows && hidden(l), by: size.height - t.minY + 12))
            }
            SpaceSwipes(browser: browser, page: l.page).frame(width: 1, height: 1).accessibilityHidden(true)
            let overAgent: CGFloat = browser.agents.isOverBar ? 60 : 0
            AgentCard(bottom: toastClearance(l, size) - 4).padding(.leading, l.sides.leading).padding(.trailing, l.sides.trailing)
            FilterPill(bottom: toastClearance(l, size) + overAgent).padding(.leading, l.sides.leading).padding(.trailing, l.sides.trailing)
            HidePill(bottom: toastClearance(l, size) + overAgent).padding(.leading, l.sides.leading).padding(.trailing, l.sides.trailing)
            ToastView(bottom: toastClearance(l, size) + overAgent + (browser.activePage?.picker != nil || browser.activePage?.filter != nil && !hidden(l) ? 56 : 0)).padding(.leading, l.sides.leading).padding(.trailing, l.sides.trailing).zIndex(3)
        }
        .frame(width: size.width, height: size.height)
        .ignoresSafeArea()
        .animation(Motion.move, value: arrangement)
        .onChange(of: arrangement, initial: true) { _, now in
            browser.canSplit = now.regular && !now.folded
            browser.showTabs(false)
        }
        .onChange(of: side, initial: true) { _, now in browser.controlsAtSide = now }
        .onChange(of: !l.underClock && !l.underTopClock && l.strip == 0, initial: true) { _, now in browser.clockHasBand = now }
        .onChange(of: atControls, initial: true) { _, now in browser.sidebarAtControlsEdge = now }
        .onChange(of: scheme, initial: true) { _, now in clock = now }
        // Hidden, the clock has no place to tell it by any more, so a hidden one stays so until the bar is back.
        .onChange(of: l.clockPlate, initial: true) { _, now in if !clockHidden, let now { clockSpot = (now, size) } }
        .modifier(ButtonUnderClock(page: browser.visible.last.map(browser.page), spot: spot, found: $buttonUnderClock))
        .onChange(of: away && !l.sidebarShows && (floats || clockHidden)) { _, now in withAnimation(Motion.move) { clockHidden = now } }
        .onChange(of: floats || clockHidden, initial: true) { _, now in browser.clockHides = now }
        .onChange(of: window.regular && tall == .regular, initial: true) { _, now in browser.roomy = now }
        .onChange(of: size.width > size.height, initial: true) { _, wide in browser.shape = wide ? "wide" : "tall" }
    }

    /// Light or dark for the clock when the page is under it; nil when it's Valerie's own background.
    private func clockScheme(_ l: StageLayout) -> ColorScheme? {
        guard l.corners == .none, browser.commandBar == nil, browser.between == nil, browser.device.welcomed, let page = browser.activePage, page.problem == nil else { return nil }
        if l.barEdge != .bottom { return l.strip > 0 && (l.sidebarShows && l.sidebarEdge == l.barEdge || browser.drawerOpen && !browser.config.mobile.tabListFromBottom) ? nil : page.scheme }
        // On Valerie's own glass.
        if l.underTopClock || l.underClock, browser.config.mobile.clockGlass == .theme { return nil }
        // With the sidebar shown the battery stands on it and the time on the page: one colour has to do for both. A clock that floats is all on the page.
        return l.sidebarShows && !(l.underTopClock && l.clockPlate != nil) ? nil : page.scheme
    }

    private func hidden(_ l: StageLayout) -> Bool { l.barEdge == .bottom && browser.activePage?.barHidden == true && !browser.drawerOpen }

    private func toastClearance(_ l: StageLayout, _ size: CGSize) -> CGFloat {
        guard let b = l.bar, l.barEdge == .bottom else { return 24 }
        return hidden(l) ? 40 : size.height - b.minY + 12
    }
}

/// Out of the way below the screen, and back.
private struct Away: ViewModifier {
    var hidden: Bool
    var by: CGFloat
    func body(content: Content) -> some View { content.offset(y: hidden ? by : 0).animation(Motion.move, value: hidden) }
}

/// Behind a clock that floats over the page: frosted glass in the page's own colour, so the clock reads well and the glass melts into
/// the page, or the bar's glass.
private struct ClockGlass: View {
    var tone: UIColor
    var themed: Bool
    @Environment(\.look) private var look

    var body: some View {
        if themed {
            Color.clear.glass(Capsule(), look: look)
        } else if #available(iOS 26.0, *) {
            Color.clear.glassEffect(.regular.tint(Color(tone).opacity(0.6)), in: Capsule())
        } else {
            Capsule().fill(.ultraThinMaterial).overlay(Capsule().fill(Color(tone).opacity(0.6)))
        }
    }
}

/// Behind the clock: the page's own colour, so that you can read the time over whatever scrolls under it.
private struct ClockBand: View {
    var height: CGFloat
    /// Valerie's background instead, when the clock has that colour.
    var plain: Bool
    @Environment(Browser.self) private var browser

    var body: some View {
        if height > 0, let page = browser.activePage, page.problem == nil, browser.between == nil {
            ZStack {
                if plain {
                    Rectangle().fill(browser.look.backdropTop)
                } else {
                    let c = Color(page.tone)
                    LinearGradient(stops: [.init(color: c.opacity(0.96), location: 0), .init(color: c.opacity(0.9), location: 0.7), .init(color: c.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct ToastView: View {
    var bottom: CGFloat
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        VStack {
            Spacer()
            if let t = browser.toast {
                HStack(spacing: 14) {
                    Text(t.text).font(.subheadline.weight(.medium)).foregroundStyle(look.text).lineLimit(2)
                    if let label = t.label {
                        Button(label) { t.run(); browser.dismissToast() }.font(.subheadline.weight(.semibold)).foregroundStyle(look.accentText)
                            .buttonStyle(.press).target()
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, t.label == nil ? 12 : 2)
                .glass(Capsule(), look: look)
                .padding(.horizontal, 20).padding(.bottom, bottom)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(t.id)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(Motion.move, value: browser.toast)
    }
}
#endif
