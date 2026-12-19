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
        ZStack {
            HStack(spacing: StageLayout.gap) {
                if shown.isEmpty {
                    EmptyStage(space: here, covered: layout.covered).modifier(Card(layout: layout)).transition(.opacity)
                } else {
                    ForEach(shown, id: \.self) { id in
                        PageSlot(id: id, covered: layout.covered)
                            .modifier(Card(layout: layout))
                            .overlay { if shown.count > 1 { SplitControls(id: id, active: id == browser.activeTab) } }
                    }
                }
            }
            .modifier(Slide(x: -moved * width))
            if moved != 0 {
                let next = here + (moved > 0 ? 1 : -1)
                if browser.state.spaces.indices.contains(next) {
                    Neighbour(space: next, covered: layout.covered).modifier(Card(layout: layout))
                        .modifier(Slide(x: ((moved > 0 ? 1 : -1) - moved) * width))
                }
            }
        }
        .animation(browser.between == nil ? Motion.space : nil, value: here)
    }
}

/// Offsets that follow the reading direction.
struct Slide: ViewModifier {
    var x: CGFloat
    @Environment(\.layoutDirection) private var direction
    func body(content: Content) -> some View { content.offset(x: direction == .leftToRight ? x : -x) }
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
            PageHost(web: page.web, covered: covered).opacity(page.painted ? 1 : 0.011)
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

    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(look.tint, lineWidth: active ? 2 : 0).allowsHitTesting(false)
            .overlay(alignment: .top) {
                Menu {
                    if !active { Button("Use This Page", systemImage: "cursorarrow.rays") { browser.go(to: id) } }
                    Button("Show Only This Page", systemImage: "rectangle") {
                        browser.edit { $0.endSplit(id); $0.activate(id) }
                    }
                    Button("Close Tab", systemImage: "xmark", role: .destructive) { browser.close(id) }
                } label: {
                    Capsule().fill(look.text.opacity(0.55)).frame(width: 34, height: 5).target(64, 28)
                }
                .accessibilityLabel("Split view options")
            }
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
