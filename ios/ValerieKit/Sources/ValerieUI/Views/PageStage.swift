#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// The page area. One page, or two side by side, plus the neighbouring space's page while you swipe between spaces.
struct PageStage: View {
    var layout: StageLayout
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let _ = SlideMeter.note("page")
        let shown = browser.visible, here = browser.state.activeSpace
        let moved = browser.between.map { $0 - Double(here) } ?? 0
        let width = layout.page.width + StageLayout.gap
        let room = layout.page.width - StageLayout.gap
        // The finger can take the divider nearly to the edge, so it stays under the finger past the point where one page closes.
        let first = room * min(0.95, max(0.05, share ?? browser.device.splitShare))
        let closing = share.flatMap { shown.count == 2 && Divider.ends($0) ? shown[$0 < 0.5 ? 0 : 1] : nil }
        ZStack {
            // Each page has its own place, so one that comes or goes never pushes the other aside.
            ZStack(alignment: .topLeading) {
                if shown.isEmpty {
                    EmptyStage(space: here, layout: layout).modifier(Card(corners: layout.corners)).transition(.opacity)
                }
                ForEach(shown, id: \.self) { id in
                    let leads = shown.count == 1 || id == shown[0]
                    let w = shown.count == 1 ? layout.page.width : leads ? first : room - first
                    // A page squeezed very thin keeps a readable width and is cut off instead.
                    let readable = max(w, min(260, layout.page.width))
                    PageSlot(id: id, layout: layout, width: readable, holds: share != nil)
                        .frame(width: readable).frame(width: w, alignment: .leading)
                        .overlay { Color.black.opacity(closing == id ? 0.35 : 0).allowsHitTesting(false).animation(Motion.fade, value: closing) }
                        .modifier(Card(corners: layout.corners))
                        .overlay { if shown.count > 1 { SplitControls(id: id, active: id == browser.activeTab, outlined: layout.corners == .all, top: layout.inset.top) } }
                        .modifier(Slide(x: leads ? 0 : first + StageLayout.gap))
                        // The page you use passes over the other when they swap sides.
                        .zIndex(id == browser.activeTab ? 1 : 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .leading) {
                if shown.count == 2 { Divider(room: room, first: first, pair: shown, share: $share).modifier(Slide(x: first + StageLayout.gap / 2 - 22)) }
            }
            .overlay { if browser.canSplit, !shown.isEmpty { SplitDrop() } }
            .modifier(Slide(x: -moved * width))
            if moved != 0 {
                let next = here + (moved > 0 ? 1 : -1)
                if browser.state.spaces.indices.contains(next) {
                    Neighbour(space: next, layout: layout).modifier(Card(corners: layout.corners))
                        .modifier(Slide(x: ((moved > 0 ? 1 : -1) - moved) * width))
                }
            }
        }
        .clipShape(Frame(radius: layout.corners == .all ? 16 : layout.sidebar != nil ? 0 : nil))
        .animation(browser.between == nil ? Motion.space : nil, value: here)
    }

    /// The first page's part of the width while a finger moves the divider.
    @State private var share: Double?

    private nonisolated struct Frame: Shape {
        /// Nil: nothing is cut off.
        var radius: CGFloat?
        func path(in r: CGRect) -> Path { radius.map { Path(roundedRect: r, cornerRadius: $0, style: .continuous) } ?? Path(r.insetBy(dx: -4000, dy: -4000)) }
    }
}

/// Between two pages: drag it to share the width, all the way over to be left with one page.
private struct Divider: View {
    var room: CGFloat
    var first: CGFloat
    var pair: [TabID]
    @Binding var share: Double?
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.layoutDirection) private var direction
    @Environment(\.scenePhase) private var phase
    @State private var began: Double?
    @State private var swipe = Crossing()
    @GestureState private var held = false

    var body: some View {
        Capsule().fill(look.text.opacity(began == nil ? 0.35 : 0.8)).frame(width: 5, height: began == nil ? 44 : 60)
            .frame(width: 44, height: 112).contentShape(Rectangle())
            .contentShape(.hoverEffect, Capsule()).hoverEffect(.lift)
            .animation(Motion.fade, value: began)
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .updating($held) { _, held, _ in held = true }
                .onChanged { v in
                    // As another app opens, iOS reports the finger at a place where it isn't.
                    guard phase == .active else { return }
                    let from = began ?? first / room
                    began = from
                    let at = from + step(v.translation.width)
                    share = min(1, max(0, at))
                    if swipe.moved(past: ends(at)) { browser.feel(.threshold) }
                }
                .onEnded { v in
                    guard phase == .active, let began else { return callOff() }
                    finish(began + step(v.translation.width), speed: step(v.velocity.width))
                })
            .onChange(of: held) { if !held { callOff() } }
            .onChange(of: phase) { if phase != .active { callOff() } }
            .onTapGesture(count: 2) { settle(0.5) }
            .accessibilityElement().accessibilityLabel("Divider").accessibilityIdentifier("divider").accessibilityValue("\(Int(first / room * 100))%")
            .accessibilityAdjustableAction { settle(min(0.8, max(0.2, first / room + ($0 == .increment ? 0.1 : -0.1)))) }
    }

    private func step(_ dx: CGFloat) -> Double { Double((direction == .leftToRight ? dx : -dx) / room) }

    /// So far over that only one page stays.
    static func ends(_ at: Double) -> Bool { at < 0.16 || at > 0.84 }
    private func ends(_ at: Double) -> Bool { Self.ends(at) }

    /// The system took the touch away, or another app opened: the pages go back to where they were.
    private func callOff() {
        guard began != nil else { return }
        (began, swipe) = (nil, Crossing())
        withAnimation(Motion.move) { share = nil }
    }

    private func finish(_ at: Double, speed: Double) {
        began = nil
        let end = at + speed * 0.12
        if swipe.ended(acts: ends(end)) { browser.feel(.threshold) }
        if ends(end) {
            let stays = end < 0.16 ? pair[1] : pair[0]
            browser.endSplit(stays, showing: stays)
            return withAnimation(Motion.move) { share = nil }
        }
        settle(abs(at - 0.5) < 0.03 ? 0.5 : min(0.75, max(0.25, at)), from: at, speed: speed)
    }

    /// `speed` is the finger's, in widths a second, so the divider goes on at its pace.
    private func settle(_ to: Double, from: Double? = nil, speed: Double = 0) {
        let left = (to - (from ?? first / room)) * room
        withAnimation(Motion.slide(over: left, speed: speed * room)) { (browser.device.splitShare, share) = (to, nil) }
        browser.feel(.snap)
    }
}

/// Offsets that follow the reading direction.
struct Slide: ViewModifier {
    var x: CGFloat
    func body(content: Content) -> some View { content.offset(x: x) }
}

private struct Card: ViewModifier {
    var corners: StageLayout.Corners
    func body(content: Content) -> some View {
        let top: CGFloat = corners == .none ? 0 : 16, bottom: CGFloat = corners == .all ? 16 : 0
        content.clipShape(UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous))
    }
}

/// The space you're swiping towards: the picture of its page, or its start page.
private struct Neighbour: View {
    var space: Int
    var layout: StageLayout
    @Environment(Browser.self) private var browser

    var body: some View {
        if let id = browser.state.spaces[space].active {
            Picture(id: id)
        } else {
            EmptyStage(space: space, layout: layout).environment(\.look, browser.theme(at: space)).allowsHitTesting(false)
        }
    }
}

struct Picture: View {
    var id: TabID
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        GeometryReader { g in
            if let i = browser.pictures.image(id) {
                Image(uiImage: i).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: g.size.width, height: g.size.height, alignment: .top).clipped()
            } else {
                ZStack {
                    Color(look.light ? .white : UIColor(look.bg1))
                    SiteIcon(url: browser.state.tabs[id]?.url ?? "", title: browser.state.tabs[id]?.title ?? "", size: 44, fetches: !browser.isPrivate(id)).opacity(0.7)
                }
            }
        }
    }
}

private struct PageSlot: View {
    var id: TabID
    var layout: StageLayout
    /// The width the page ends at, and whether it keeps the one it has while the divider moves.
    var width: CGFloat
    var holds: Bool
    @Environment(Browser.self) private var browser

    var body: some View {
        let _ = browser.remakes
        let page = browser.page(id)
        ZStack {
            PageHost(web: page.web, covered: layout.covered, noClock: layout.underTopClock || layout.besideClock != nil && layout.inset.top == 0, underClock: layout.underClock, width: width, holds: holds, slides: browser.sidebarSlides)
                .opacity(page.problem == nil ? 1 : 0.011)
            // Over the page until it has drawn, then fades away, so nothing behind it shows through meanwhile.
            if !page.painted { Picture(id: id).allowsHitTesting(false).accessibilityHidden(true).transition(.opacity) }
            if let p = page.problem { ProblemView(problem: p, layout: layout) { page.reload() }.transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.12), value: page.painted)
        .onAppear { browser.shown(id) }
        .accessibilityElement(children: .contain)
    }
}

private struct SplitControls: View {
    var id: TabID
    var active: Bool
    /// Cards get a line around the page you're using; pages that reach the edges only a tinted handle.
    var outlined: Bool
    var top: CGFloat
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var asking = false

    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(look.tint, lineWidth: active && outlined ? 2 : 0).allowsHitTesting(false)
            .overlay(alignment: .top) {
                Capsule().fill(active && !outlined ? look.accentText : look.text.opacity(0.75)).frame(width: 34, height: 5)
                    .padding(.horizontal, 9).padding(.vertical, 6).background(Color(look.bg1).opacity(0.75), in: Capsule())
                    .padding(.top, 5).frame(width: 88, height: 44, alignment: .top)
                    .allowsHitTesting(false)
                    .overlay { PageHandle(id: id, browser: browser, look: look) { asking = true } }
                    .accessibilityElement().accessibilityLabel("Page options").accessibilityIdentifier(active ? "handle-active" : "handle-other")
                    .accessibilityAddTraits(.isButton).accessibilityAction { asking = true }
                    .confirmationDialog(browser.state.tabs[id]?.displayTitle ?? "", isPresented: $asking) {
                        if !active { Button("Use This Page") { browser.go(to: id) } }
                        Button("Show Only This Page") { browser.endSplit(id, showing: id) }
                        Button("Swap Sides") { swap() }
                        Button("Close Tab", role: .destructive) { withAnimation(Motion.move) { browser.close(id) } }
                    }
                    .padding(.top, top)
            }
    }

    private func swap() {
        guard let pair = browser.state.split(containing: id) else { return }
        withAnimation(Motion.move) { browser.edit { $0.makeSplit(pair[1], pair[0]) } }
    }
}

struct ProblemView: View {
    var problem: PageProblem
    var layout: StageLayout
    var retry: () -> Void
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Mark(size: 64, ink: look.text.opacity(0.28), dot: look.tint)
                    .padding(.leading, -16)
                Text(problem.title).font(.title2.weight(.bold)).foregroundStyle(look.text).accessibilityAddTraits(.isHeader)
                Text(problem.detail).font(.body).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true)
                // One below the other when large text needs the width.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { buttons }
                    VStack(alignment: .leading, spacing: 12) { buttons }
                }
                .padding(.top, 10)
                if problem.fix == .openAnyway {
                    Button("Open Anyway") { if let page = browser.activePage { browser.openAnyway(problem, in: page) } }
                        .font(.body.weight(.medium)).foregroundStyle(look.accentText).frame(minHeight: 44).buttonStyle(.press)
                } else if let fix = problem.fix {
                    HStack(spacing: 12) {
                        Button(fix == .signIn ? "Sign In to Tailscale" : "Set Up Tailscale in Valerie") { browser.vpn.signIn() }
                            .font(.body.weight(.medium)).foregroundStyle(look.accentText).frame(minHeight: 44).buttonStyle(.press)
                        if browser.vpn.phase == .connecting { ProgressView() }
                    }
                    if case .failed(let why) = browser.vpn.phase { Text(verbatim: why).font(.callout).foregroundStyle(look.dim).accessibilityIdentifier("vpn-trouble") }
                }
            }
            .frame(maxWidth: 420, alignment: .leading).padding(28)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom)
        .safeAreaPadding(.bottom, layout.covered + 8)
        .modifier(Clear(layout: layout))
        .background(Backdrop())
    }

    @ViewBuilder private var buttons: some View {
        Button(action: retry) {
            Text("Try Again").font(.body.weight(.semibold)).foregroundStyle(look.onAccent).padding(.horizontal, 22).frame(minHeight: 46).background(look.tint, in: Capsule())
        }
        .buttonStyle(.press)
        if problem.mayNeedVPN, browser.vpn.canTurnOn {
            Button { browser.vpn.turnOn() } label: {
                Text("Turn On VPN").font(.body.weight(.semibold)).foregroundStyle(look.text).padding(.horizontal, 22).frame(minHeight: 46).background(look.tile, in: Capsule())
            }
            .buttonStyle(.press).accessibilityIdentifier("vpn-turn-on")
        }
    }
}

/// Keeps what Valerie draws itself clear of the clock, the camera and the controls at the side. Web pages do so by themselves.
private struct Clear: ViewModifier {
    var layout: StageLayout
    func body(content: Content) -> some View {
        let i = layout.inset
        content.safeAreaPadding(EdgeInsets(top: max(i.top, layout.clockRoom), leading: i.leading, bottom: layout.covered > 0 ? 0 : i.bottom, trailing: i.trailing))
    }
}

/// What a space shows with no page open: its start page, or the Mobile launcher.
struct EmptyStage: View {
    var space: Int
    var layout: StageLayout
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let s = browser.state.spaces[space], covered = layout.covered
        ZStack {
            Color.white.opacity(layout.corners == .none ? 0 : look.light ? 0.28 : 0.03)
            Group {
                switch s.kind {
                case .mobile: Launcher(space: space, covered: covered)
                case .private: PrivateStart(covered: covered)
                case .shared: StartPage(space: space, covered: covered)
                }
            }
            .modifier(Clear(layout: layout))
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            guard browser.config.mobile.doubleTapPage == .commandBar else { return }
            browser.feel(.snap)
            browser.commandBar = .newTab
        }
        .onDrop(of: BarDrop.types, isTargeted: nil) { items in
            guard let id = browser.dragging else {
                browser.take(items) { browser.open($0) }
                return true
            }
            // Private tabs aren't made by dropping one there, as with the space's icon.
            guard browser.space.kind != .private || browser.state.place(of: id)?.space == space else { return false }
            browser.leaveSplitIfDraggedOut(id)
            browser.openHere(id)
            // The list it came from may not be told: you can be in another space by now.
            browser.dragEnded()
            return true
        }
    }
}

private struct StartPage: View {
    var space: Int
    var covered: CGFloat
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        Button { browser.commandBar = .newTab } label: {
            ZStack {
                Color.clear
                if browser.config.startPage != "blank" {
                    Mark(size: 108, ink: look.text.opacity(0.24), dot: look.tint.opacity(0.75), draws: true).id(browser.state.spaces[space].name)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.bottom, covered)
        .accessibilityLabel("Search or go to a site")
    }
}

private struct PrivateStart: View {
    var covered: CGFloat
    @Environment(\.look) private var look
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "eye.slash").font(.system(size: 34, weight: .medium)).foregroundStyle(look.dim)
            Text("Private tabs").font(.title3.weight(.semibold)).foregroundStyle(look.text)
            Text("Valerie forgets these pages, their cookies and what you search for when you close them. They never sync.")
                .font(.subheadline).foregroundStyle(look.dim).multilineTextAlignment(.center)
        }
        .frame(maxWidth: 300).padding(.bottom, covered)
    }
}
#endif
