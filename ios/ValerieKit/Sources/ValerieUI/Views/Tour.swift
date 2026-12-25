#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// Where the parts that the tour points at are right now.
struct TourSpots: PreferenceKey {
    static let defaultValue: [TourStep.Spot: Anchor<CGRect>] = [:]
    static func reduce(value: inout [TourStep.Spot: Anchor<CGRect>], nextValue: () -> [TourStep.Spot: Anchor<CGRect>]) { value.merge(nextValue()) { $1 } }
}

extension View {
    /// Lets the tour point at this.
    func tourSpot(_ s: TourStep.Spot, _ here: Bool = true) -> some View {
        transformAnchorPreference(key: TourSpots.self, value: .bounds) { if here { $0[s] = $1 } }
    }

    /// The tour, over everything that has a `tourSpot`.
    func tour(_ browser: Browser) -> some View {
        overlayPreferenceValue(TourSpots.self) { spots in
            if let step = browser.tour {
                GeometryReader { g in
                    let s = g.safeAreaInsets, size = CGSize(width: g.size.width + s.leading + s.trailing, height: g.size.height + s.top + s.bottom)
                    let found = spots.mapValues { g[$0].offsetBy(dx: s.leading, dy: s.top) }
                    TourLayer(step: step, spots: found, size: size, safe: s).ignoresSafeArea()
                }
                // Out of the way while you try what it shows, and back afterwards.
                .opacity(browser.commandBar == nil && browser.sheet == nil ? 1 : 0).allowsHitTesting(browser.commandBar == nil && browser.sheet == nil)
                .animation(Motion.fade, value: browser.commandBar == nil)
                .transition(.opacity)
            }
        }
    }
}

extension Browser {
    /// Shown once, right after the first setup. After that only Settings starts it.
    func startTour() {
        showTabs(false)
        withAnimation(Motion.move.delay(0.35)) { tour = TourStep.ID.allCases.first }
    }

    /// After the first setup: the two swipes you need most, or all of it (`mobile.first_tour`), and then you can type.
    func startFirstTour() {
        settingUp = true
        guard config.mobile.tour else { return endTour() }
        guard config.mobile.firstTourShort else { return startTour() }
        showTabs(false)
        withAnimation(Motion.move.delay(0.35)) { tour = state.spaces.count > 1 ? .spaces : .tabs }
    }

    func endTour() {
        withAnimation(Motion.fade) { tour = nil }
        guard settingUp else { return }
        settingUp = false
        showTabs(false)
        if config.mobile.setupEndsInSearch { commandBar = .newTab }
    }
}

private struct TourLayer: View {
    var step: TourStep.ID
    var spots: [TourStep.Spot: CGRect]
    var size: CGSize
    var safe: EdgeInsets
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var card = CGSize(width: 340, height: 170)
    /// You did what this step shows.
    @State private var did = false
    @State private var wasHidden = false
    @AccessibilityFocusState private var reading: Bool

    private var place: TourPlace {
        let bar = spots[.bar].flatMap { onScreen($0) ? $0 : nil }, m = browser.config.mobile
        let controls: TourPlace.Controls = bar.map { $0.width >= $0.height ? .bottom : $0.midX > size.width / 2 ? .right : .left } ?? (browser.hasSidebar ? .inSidebar : .bottom)
        var place = TourPlace(controls: controls,
                         sidebar: browser.hasSidebar, device: browser.fromOtherDevices.first?.device, saveButton: controls == .inSidebar ? m.sidebarSaveButton : m.saveButton, spaces: browser.state.spaces.count,
                         mobile: m.spaceEnabled ? m.spaceName : nil, swipes: m.swipeCloses && m.swipeKeeps)
        (place.customizes, place.synced) = (m.customizes && m.customizeInTour, browser.sync.isOn)
        place.doubleTap = m.doubleTapPage == .commandBar
        place.short = browser.settingUp && m.firstTourShort
        place.sidebarSwipes = browser.hasSidebar && (controls == .right || controls == .left) && (m.sidebar == .never || (browser.sidebarSide == .right) == (controls == .right))
        place.iconsSideways = m.iconsSwipeSideways(besideSidebar: place.sidebarSwipes)
        return place
    }

    var body: some View {
        let steps = TourStep.steps(in: place), at = steps.firstIndex { $0.id == step } ?? steps.count - 1, now = steps[at]
        // The save button is only there with a page, so without one the step points at the bar it's going to be in.
        let spot = (spots[now.spot] ?? (now.spot == .save ? spots[.bar] : nil)).flatMap { onScreen($0) ? $0.intersection(CGRect(origin: .zero, size: size)) : nil }
        let area = CGRect(x: safe.leading + 16, y: safe.top + 12, width: size.width - safe.leading - safe.trailing - 32, height: size.height - safe.top - max(safe.bottom, 12) - 24)
        let width = min(360, area.width)
        ZStack(alignment: .topLeading) {
            Spotlight(hole: hole(spot)).fill(.black.opacity(look.light ? 0.45 : 0.6), style: FillStyle(eoFill: true))
                // The spot itself stays live, so you can try it.
                .contentShape(Spotlight(hole: hole(spot)), eoFill: true).onTapGesture {}
                .accessibilityHidden(true)
            if let spot {
                let r = hole(spot)
                RoundedRectangle(cornerRadius: Spotlight.radius(r), style: .continuous).strokeBorder(look.tint, lineWidth: 2)
                    .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY).allowsHitTesting(false).accessibilityHidden(true)
                if let move = now.move, !did { Finger(move: move, in: spot).id(step).allowsHitTesting(false).accessibilityHidden(true) }
            }
            TourCard(step: now, at: at, of: steps.count, did: did, short: place.short, reading: $reading) { next(after: at, in: steps) }
            // You did it, so there's nothing left to read. VoiceOver goes on when you say so.
            .task(id: did) {
                guard did, place.short, !UIAccessibility.isVoiceOverRunning else { return }
                try? await Task.sleep(for: .seconds(1.3))
                if !Task.isCancelled { next(after: at, in: steps) }
            }
            .frame(width: width)
            .onGeometryChange(for: CGSize.self, of: \.size) { card = $0 }
            .offset(offset(TourStep.card(card, beside: spot.map(hole), in: area)))
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .animation(Motion.move, value: step)
        .animation(Motion.move, value: spot)
        .onAppear {
            reading = true
            // It shows the sidebar, so one that you keep hidden comes out for the tour and goes back after it.
            if browser.hasSidebar, !browser.sidebarShown {
                wasHidden = true
                browser.slideSidebar(to: true)
            }
        }
        .onDisappear { if wasHidden, browser.sidebarShown { browser.slideSidebar(to: false) } }
        .onChange(of: browser.pageSaved) { tried(.save) }
        .onChange(of: browser.state.activeSpace) { tried(.spaces) }
        .onChange(of: browser.commandBar) { _, now in if now == nil { tried(.search) } }
        .onChange(of: browser.asks.entries.count) { tried(.customize) }
        .onChange(of: browser.drawerOpen) { _, open in if open { tried(.tabs) } }
        .onChange(of: browser.sidebarShown) { tried(.sidebar) }
    }

    private func offset(_ p: CGPoint) -> CGSize { CGSize(width: p.x, height: p.y) }
    private func onScreen(_ r: CGRect) -> Bool { r.width > 1 && r.height > 1 && CGRect(origin: .zero, size: size).intersects(r) }
    private func hole(_ r: CGRect?) -> CGRect { r.map { $0.insetBy(dx: -6, dy: -6) } ?? CGRect(x: size.width / 2, y: size.height, width: 0, height: 0) }

    private func tried(_ what: TourStep.ID) {
        guard what == step, !did else { return }
        withAnimation(Motion.move) { did = true }
    }

    private func next(after at: Int, in steps: [TourStep]) {
        if at + 1 < steps.count { go(to: steps[at + 1].id) } else { browser.endTour() }
    }

    private func go(to next: TourStep.ID) {
        browser.showTabs(false)
        withAnimation(Motion.move) { (browser.tour, did) = (next, false) }
        reading = true
    }
}

private struct TourCard: View {
    var step: TourStep
    var at: Int
    var of: Int
    var did: Bool
    var short: Bool
    var reading: AccessibilityFocusState<Bool>.Binding
    var next: () -> Void
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let last = at + 1 == of, shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let symbol = step.symbol { Image(systemName: symbol).font(.headline).foregroundStyle(look.accentText).accessibilityHidden(true) }
                Text(verbatim: step.title).font(.headline)
                if did { Image(systemName: "checkmark.circle.fill").foregroundStyle(look.accentText).transition(.scale(scale: 0.25).combined(with: .opacity)).accessibilityLabel("Done") }
            }
            Text(verbatim: step.text).font(.subheadline).foregroundStyle(look.dim)
            if last { Text(short ? "There’s more to see: Take the Tour, in Settings." : "Take this tour again any time in Settings.").font(.footnote).foregroundStyle(look.dim).padding(.top, 2) }
            HStack(spacing: 0) {
                Text("\(at + 1) of \(of)").font(.footnote).monospacedDigit().foregroundStyle(look.dim)
                Spacer(minLength: 8)
                if !last { Button("Skip") { browser.endTour() }.font(.subheadline.weight(.medium)).foregroundStyle(look.dim).padding(.horizontal, 16).target() }
                Button(action: next) {
                    Text(last ? "Done" : "Next").font(.subheadline.weight(.semibold)).foregroundStyle(look.onAccent)
                        .padding(.horizontal, 20).frame(minHeight: 44).background(look.tint, in: Capsule())
                }
                .accessibilityIdentifier("tour-next")
            }
            .buttonStyle(.press).padding(.top, 6)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 18).padding(.trailing, 12).padding(.top, 16).padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(look.text)
        .background { shape.fill(Color(look.bg1)).shadow(color: .black.opacity(0.3), radius: 24, y: 8) }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .contain).accessibilityFocused(reading).accessibilityIdentifier("tour")
        .accessibilityAction(.escape) { browser.endTour() }
    }
}

/// Everything but the spot, which moves from one step to the next.
private nonisolated struct Spotlight: Shape {
    var hole: CGRect
    static func radius(_ r: CGRect) -> CGFloat { min(min(r.width, r.height) / 2, 32) }

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(.init(hole.minX, hole.minY), .init(hole.width, hole.height)) }
        set { hole = CGRect(x: newValue.first.first, y: newValue.first.second, width: max(0, newValue.second.first), height: max(0, newValue.second.second)) }
    }

    func path(in r: CGRect) -> Path {
        Path { p in
            p.addRect(r)
            if hole.width > 0 { p.addRoundedRect(in: hole, cornerSize: CGSize(width: Self.radius(hole), height: Self.radius(hole)), style: .continuous) }
        }
    }
}

/// A dot that makes the move three times and then stays out of the way. Still with Reduce Motion: the words say it too.
private struct Finger: View {
    var move: TourStep.Move
    var spot: CGRect
    @Environment(\.look) private var look
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var round = 0

    init(move: TourStep.Move, in spot: CGRect) { (self.move, self.spot) = (move, spot) }

    private enum Phase: CaseIterable { case away, down, moved, gone }

    var body: some View {
        if !still {
            Circle().fill(look.text.opacity(0.5)).overlay(Circle().strokeBorder(look.text.opacity(0.8), lineWidth: 1.5)).frame(width: 34, height: 34)
                .phaseAnimator(Phase.allCases, trigger: round) { dot, phase in
                    dot.scaleEffect(phase == .away ? 1.5 : phase == .down && move == .tap ? 0.8 : 1)
                        .opacity(phase == .down || phase == .moved ? 1 : 0)
                        .offset(phase == .away || phase == .down ? from : to)
                } animation: { phase in
                    switch phase {
                    case .away: nil
                    case .down: .easeOut(duration: 0.2)
                    case .moved: move == .tap ? .easeOut(duration: 0.15) : .timingCurve(0.3, 0, 0.2, 1, duration: 0.65)
                    case .gone: .easeOut(duration: 0.25)
                    }
                }
                .position(x: spot.midX, y: spot.midY)
                .task {
                    for _ in 0..<3 {
                        try? await Task.sleep(for: .seconds(round == 0 ? 0.6 : 1.7))
                        if Task.isCancelled { return }
                        round += 1
                    }
                }
        }
    }

    /// Far enough to see on the narrow controls at the side too.
    private var aside: CGFloat { min(70, max(30, spot.width * 0.25)) }

    private var from: CGSize {
        switch move {
        case .tap: .zero
        case .sideways: CGSize(width: aside, height: 0)
        case .along: CGSize(width: 0, height: 60)
        default: .zero
        }
    }

    private var to: CGSize {
        switch move {
        case .tap: .zero
        case .sideways: CGSize(width: -aside, height: 0)
        case .along: CGSize(width: 0, height: -60)
        case .up: CGSize(width: 0, height: -110)
        case .left: CGSize(width: -110, height: 0)
        case .right: CGSize(width: 110, height: 0)
        }
    }
}
#endif
