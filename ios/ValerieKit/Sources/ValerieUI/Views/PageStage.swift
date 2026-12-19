#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// The page area. One page, or two side by side, plus the neighbouring space's page while you swipe between spaces.
struct PageStage: View {
    var layout: StageLayout
    var width: CGFloat
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let shown = browser.visible, here = browser.state.activeSpace
        let moved = browser.between.map { $0 - Double(here) } ?? 0
        // Beside a sidebar or an upright bar, pages slide within their own card.
        let width = layout.card ? layout.page.width + StageLayout.gap : width
        let room = layout.page.width - StageLayout.gap
        let first = room * min(0.9, max(0.1, share ?? browser.device.splitShare))
        ZStack {
            HStack(spacing: StageLayout.gap) {
                if shown.isEmpty {
                    EmptyStage(space: here, covered: layout.covered).modifier(Card(layout: layout)).transition(.opacity)
                } else {
                    ForEach(shown, id: \.self) { id in
                        let w = shown.count == 1 ? layout.page.width : id == shown[0] ? first : room - first
                        PageSlot(id: id, covered: layout.covered)
                            // A page squeezed very thin keeps a readable width and is cut off instead.
                            .frame(width: max(w, min(260, layout.page.width))).frame(width: w, alignment: .leading)
                            .modifier(Card(layout: layout))
                            .overlay { if shown.count > 1 { SplitControls(id: id, active: id == browser.activeTab) } }
                    }
                }
            }
            .overlay(alignment: .leading) {
                if shown.count == 2 { Divider(room: room, first: first, pair: shown, share: $share).modifier(Slide(x: first + StageLayout.gap / 2 - 22)) }
            }
            .overlay { if browser.canSplit, !shown.isEmpty, let d = browser.dragging, browser.state.tabs[d] != nil, shown != [d] { SplitDrop() } }
            .modifier(Slide(x: -moved * width))
            if moved != 0 {
                let next = here + (moved > 0 ? 1 : -1)
                if browser.state.spaces.indices.contains(next) {
                    Neighbour(space: next, covered: layout.covered).modifier(Card(layout: layout))
                        .modifier(Slide(x: ((moved > 0 ? 1 : -1) - moved) * width))
                }
            }
        }
        .clipShape(Frame(on: layout.card))
        .animation(browser.between == nil ? Motion.space : nil, value: here)
    }

    /// The first page's part of the width while a finger moves the divider.
    @State private var share: Double?

    private nonisolated struct Frame: Shape {
        var on: Bool
        func path(in r: CGRect) -> Path { on ? Path(roundedRect: r, cornerRadius: 16, style: .continuous) : Path(r.insetBy(dx: -4000, dy: -4000)) }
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
    @State private var began: Double?

    var body: some View {
        Capsule().fill(look.text.opacity(began == nil ? 0.35 : 0.8)).frame(width: 5, height: began == nil ? 44 : 60)
            .frame(width: 44, height: 112).contentShape(Rectangle())
            .contentShape(.hoverEffect, Capsule()).hoverEffect(.lift)
            .animation(Motion.fade, value: began)
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { v in
                    let from = began ?? first / room
                    began = from
                    share = min(1, max(0, from + step(v.translation.width)))
                }
                .onEnded { v in finish((began ?? 0.5) + step(v.translation.width), speed: step(v.velocity.width)) })
            .onTapGesture(count: 2) { settle(0.5) }
            .accessibilityElement().accessibilityLabel("Divider").accessibilityIdentifier("divider").accessibilityValue("\(Int(first / room * 100))%")
            .accessibilityAdjustableAction { settle(min(0.8, max(0.2, first / room + ($0 == .increment ? 0.1 : -0.1)))) }
    }

    private func step(_ dx: CGFloat) -> Double { Double((direction == .leftToRight ? dx : -dx) / room) }

    private func finish(_ at: Double, speed: Double) {
        began = nil
        let end = at + speed * 0.12
        if end < 0.16 || end > 0.84 {
            let stays = end < 0.16 ? pair[1] : pair[0]
            browser.endSplit(stays, showing: stays)
            share = nil
            return Haptic.tap(browser.config.mobile.haptics)
        }
        settle(abs(at - 0.5) < 0.03 ? 0.5 : min(0.75, max(0.25, at)))
    }

    private func settle(_ to: Double) {
        withAnimation(Motion.move) { (browser.device.splitShare, share) = (to, nil) }
        Haptic.tap(browser.config.mobile.haptics, .soft)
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
    @State private var began: Double?

    var body: some View {
        Capsule().fill(look.text.opacity(began == nil ? 0.35 : 0.8)).frame(width: 5, height: began == nil ? 44 : 60)
            .frame(width: 44, height: 112).contentShape(Rectangle())
            .contentShape(.hoverEffect, Capsule()).hoverEffect(.lift)
            .animation(Motion.fade, value: began)
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { v in
                    let from = began ?? first / room
                    began = from
                    share = min(1, max(0, from + step(v.translation.width)))
                }
                .onEnded { v in finish((began ?? 0.5) + step(v.translation.width), speed: step(v.velocity.width)) })
            .onTapGesture(count: 2) { settle(0.5) }
            .accessibilityElement().accessibilityLabel("Divider").accessibilityIdentifier("divider").accessibilityValue("\(Int(first / room * 100))%")
            .accessibilityAdjustableAction { settle(min(0.8, max(0.2, first / room + ($0 == .increment ? 0.1 : -0.1)))) }
    }

    private func step(_ dx: CGFloat) -> Double { Double((direction == .leftToRight ? dx : -dx) / room) }

    private func finish(_ at: Double, speed: Double) {
        began = nil
        let end = at + speed * 0.12
        if end < 0.16 || end > 0.84 {
            let stays = end < 0.16 ? pair[1] : pair[0]
            browser.endSplit(stays, showing: stays)
            share = nil
            return Haptic.tap(browser.config.mobile.haptics)
        }
        settle(abs(at - 0.5) < 0.03 ? 0.5 : min(0.75, max(0.25, at)))
    }

    private func settle(_ to: Double) {
        withAnimation(Motion.move) { (browser.device.splitShare, share) = (to, nil) }
        Haptic.tap(browser.config.mobile.haptics, .soft)
    }
}

/// Offsets that follow the reading direction.
struct Slide: ViewModifier {
    var x: CGFloat
    func body(content: Content) -> some View { content.offset(x: x) }
}

private struct Card: ViewModifier {
    var layout: StageLayout
    func body(content: Content) -> some View {
        let r: CGFloat = 16
        content.clipShape(UnevenRoundedRectangle(topLeadingRadius: r, bottomLeadingRadius: layout.card ? r : 0, bottomTrailingRadius: layout.card ? r : 0, topTrailingRadius: r, style: .continuous))
    }
}

/// The space you're swiping towards: the picture of its page, or its start page.
private struct Neighbour: View {
    var space: Int
    var covered: CGFloat
    @Environment(Browser.self) private var browser

    var body: some View {
        if let id = browser.state.spaces[space].active {
            Picture(id: id)
        } else {
            EmptyStage(space: space, covered: covered).environment(\.look, browser.theme(at: space)).allowsHitTesting(false)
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
    var covered: CGFloat
    @Environment(Browser.self) private var browser

    var body: some View {
        let page = browser.page(id)
        ZStack {
            if !page.painted { Picture(id: id).transition(.opacity) }
            PageHost(web: page.web, covered: covered).opacity(page.painted && page.problem == nil ? 1 : 0.011)
            if let p = page.problem { ProblemView(problem: p, covered: covered) { page.reload() }.transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.12), value: page.painted)
        .onAppear { browser.shown(id) }
        .accessibilityElement(children: .contain)
    }
}

private struct SplitControls: View {
    var id: TabID
    var active: Bool
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var asking = false

    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(look.tint, lineWidth: active ? 2 : 0).allowsHitTesting(false)
            .overlay(alignment: .top) {
                Capsule().fill(look.text.opacity(0.75)).frame(width: 34, height: 5)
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
            }
    }

    private func swap() {
        guard let pair = browser.state.split(containing: id) else { return }
        withAnimation(Motion.move) { browser.edit { $0.makeSplit(pair[1], pair[0]) } }
    }
}

struct ProblemView: View {
    var problem: PageProblem
    var covered: CGFloat
    var retry: () -> Void
    @Environment(\.look) private var look

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Mark(size: 64, ink: look.text.opacity(0.28), dot: look.tint)
                    .padding(.leading, -16)
                Text(problem.title).font(.title2.weight(.bold)).foregroundStyle(look.text).accessibilityAddTraits(.isHeader)
                Text(problem.detail).font(.body).foregroundStyle(look.dim).fixedSize(horizontal: false, vertical: true)
                Button(action: retry) {
                    Text("Try Again").font(.body.weight(.semibold)).foregroundStyle(look.onAccent).padding(.horizontal, 22).frame(minHeight: 46).background(look.tint, in: Capsule())
                }
                .buttonStyle(.press).padding(.top, 10)
            }
            .frame(maxWidth: 420, alignment: .leading).padding(28)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.bottom)
        .safeAreaPadding(.bottom, covered + 8)
        .background(Backdrop())
    }
}

/// What a space shows with no page open: its start page, or the Mobile launcher.
struct EmptyStage: View {
    var space: Int
    var covered: CGFloat
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let s = browser.state.spaces[space]
        ZStack {
            Color.white.opacity(look.light ? 0.28 : 0.03)
            switch s.kind {
            case .mobile: Launcher(space: space, covered: covered)
            case .private: PrivateStart(covered: covered)
            case .shared: StartPage(space: space, covered: covered)
            }
        }
        .contentShape(Rectangle())
        .onDrop(of: BarDrop.types, isTargeted: nil) { items in
            if let id = browser.dragging { browser.go(to: id) } else { browser.take(items) { browser.open($0) } }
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
