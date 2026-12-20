#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// The controls in the strip where an iPhone Duo has its clock and camera: what you do with the page at the top, where you
/// go at the bottom, near your thumb. They stay in the same places, with the sidebar shown or hidden.
struct Strip: View {
    var layout: StageLayout
    var folded: Bool
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var timer = HoverTimer()

    var body: some View {
        let plan = StripPlan(height: layout.bar?.height ?? 0, browser)
        VStack(spacing: 0) {
            if browser.activeTab != nil {
                Group {
                    StepButton(back: true)
                    if plan.forward { StepButton(back: false) }
                    if plan.reload { ReloadButton(width: 52, height: StripPlan.item) }
                    if browser.config.mobile.saveButton { SaveButton(width: 52, height: StripPlan.item).tourSpot(.save) }
                }
                .modifier(Grouped())
                .transition(.opacity)
            }
            Spacer(minLength: StripPlan.gap)
            Group {
                if plan.allSpaces {
                    SpaceIcons(size: CGSize(width: 52, height: StripPlan.space), mark: StripPlan.space, goesHome: true).padding(.vertical, StripPlan.inset)
                } else {
                    SpaceButton(height: StripPlan.item)
                }
            }
            .modifier(Grouped())
            .padding(.bottom, StripPlan.gap)
            Group {
                Button { browser.commandBar = browser.activeTab == nil ? .newTab : .thisTab } label: {
                    Image(systemName: "magnifyingglass").font(.system(size: 18, weight: .semibold)).target(52, StripPlan.item)
                }
                .accessibilityLabel("Search or go to a site").accessibilityIdentifier("search")
                .contextMenu { PageMenu() }.tourSpot(.search)
                if plan.newTab {
                    Button { browser.home(); browser.commandBar = .newTab } label: {
                        Image(systemName: "plus").font(.system(size: 18, weight: .semibold)).target(52, StripPlan.item)
                    }
                    .accessibilityLabel("New tab").contextMenu { NewTabMenu() }
                }
                if layout.sidebar == nil {
                    TabCount(height: StripPlan.item)
                } else if !folded {
                    SidebarToggle(shown: layout.sidebarShows, edge: layout.sidebarEdge).frame(width: 52, height: StripPlan.item).tourSpot(.sidebarButton)
                }
            }
            .modifier(Grouped())
        }
        .buttonStyle(.press).foregroundStyle(look.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // All of the side below the clock takes swipes, not only where the buttons are.
        .contentShape(Wider(by: layout.reach))
        .modifier(BarSwipes(edge: layout.barEdge, pulls: pulls))
        .onDrop(of: BarDrop.types, delegate: BarDrop(browser: browser, timer: timer) {
            if layout.sidebar == nil { browser.showTabs(true) } else if !browser.sidebarShown { browser.slideSidebar(to: true) }
        })
        .animation(Motion.fade, value: browser.activeTab == nil)
        .accessibilityElement(children: .contain).accessibilityIdentifier("bar")
        .modifier(SpaceActions())
        .tourSpot(.bar)
    }

    private nonisolated struct Wider: Shape {
        var by: StageLayout.Insets
        func path(in r: CGRect) -> Path { Path(CGRect(x: r.minX - by.leading, y: r.minY, width: r.width + by.leading + by.trailing, height: r.height)) }
        // The sides run in the reading direction.
        var layoutDirectionBehavior: LayoutDirectionBehavior { .mirrors }
    }

    private var pulls: BarSwipes.Pulls {
        guard let s = layout.sidebar else { return .tabs }
        return folded || layout.sidebarEdge != layout.barEdge ? .nothing : .sidebar(width: s.width)
    }

    private struct Grouped: ViewModifier {
        @Environment(\.look) private var look
        func body(content: Content) -> some View {
            let shape = Capsule(style: .circular)
            VStack(spacing: 0) { content }.frame(width: 52).clipShape(shape).glass(shape, look: look)
        }
    }
}

extension StripPlan {
    init(height: CGFloat, _ browser: Browser) {
        self.init(height: height, spaces: browser.state.spaces.count, save: browser.config.mobile.saveButton)
    }
}

/// Back or forward, always in its place and dim when there's nowhere to go. Hold it for the list.
private struct StepButton: View {
    var back: Bool
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let page = browser.activePage, can = back ? page?.canGoBack == true : page?.canGoForward == true
        Button { back ? page?.web.goBack() : page?.web.goForward() } label: {
            Image(systemName: back ? "chevron.backward" : "chevron.forward").font(.system(size: 17, weight: .semibold)).opacity(can ? 1 : 0.32).target(52, StripPlan.item)
        }
        .disabled(!can).accessibilityLabel(back ? "Back" : "Forward")
        .contextMenu { if can, let page { StepMenu(page: page, back: back) } }
    }
}

struct StepMenu: View {
    var page: Page
    var back: Bool
    var body: some View {
        let list = page.web.backForwardList
        ForEach(Array((back ? list.backList.reversed() : list.forwardList).prefix(8).enumerated()), id: \.offset) { _, item in
            Button { page.web.go(to: item) } label: { Text(verbatim: item.title?.isEmpty == false ? item.title! : Routing.site(item.url.absoluteString)) }
        }
    }
}

#endif
