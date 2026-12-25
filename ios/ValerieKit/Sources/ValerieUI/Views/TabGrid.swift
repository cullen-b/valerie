#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// Every tab of the space as a picture of its page (`mobile.tab_grid`): pinch a page small, or hold the tab count.
struct TabGridLayer: View {
    @Environment(Browser.self) private var browser
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            if browser.gridOpen { TabGrid().transition(still ? .opacity : .scale(scale: 1.12).combined(with: .opacity)) }
        }
        .animation(still ? Motion.fade : Motion.move, value: browser.gridOpen)
        .onChange(of: browser.commandBar) { if browser.commandBar != nil { browser.gridOpen = false } }
    }
}

private struct TabGrid: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        let s = browser.state, i = s.activeSpace, saved = (browser.space.kind == .shared ? s.shownFavorites : []) + s.savedTabs(in: i), today = browser.space.today
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: browser.space.name).font(.title3.weight(.semibold)).foregroundStyle(look.text).lineLimit(1).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                Button { browser.gridOpen = false } label: { Text("Done").fontWeight(.semibold).foregroundStyle(look.accentText).target() }
                    .buttonStyle(.press).accessibilityIdentifier("close-grid")
            }
            .padding(.horizontal, 20).frame(minHeight: 52)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        if today.isEmpty && saved.isEmpty {
                            Text("No tabs here yet").foregroundStyle(look.dim).frame(maxWidth: .infinity, minHeight: 160)
                        }
                        if !today.isEmpty { cards(today) }
                        if !saved.isEmpty {
                            Text("Saved").font(.subheadline.weight(.semibold)).foregroundStyle(look.dim).accessibilityAddTraits(.isHeader)
                            cards(saved)
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 24)
                    .animation(Motion.move, value: today + saved)
                }
                .scrollIndicators(.hidden)
                .onAppear { if let id = browser.activeTab { reader.scrollTo(id, anchor: .center) } }
            }
            SpaceSwitcher().frame(height: 60)
        }
        .background { Backdrop().ignoresSafeArea() }
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal).accessibilityIdentifier("tab-grid")
        .accessibilityAction(.escape) { browser.gridOpen = false }
    }

    private func cards(_ ids: [TabID]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width == .regular ? 190 : 148), spacing: 14)], spacing: 18) {
            ForEach(ids, id: \.self) { TabCard(id: $0).id($0) }
        }
    }
}

private struct TabCard: View {
    var id: TabID
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var picture: UIImage?

    var body: some View {
        if let tab = browser.state.tabs[id] {
            let here = id == browser.activeTab, shape = RoundedRectangle(cornerRadius: 16, style: .continuous), saved = browser.state.isSaved(id)
            VStack(spacing: 6) {
                Button { open(here) } label: {
                    Color.clear.aspectRatio(0.8, contentMode: .fit)
                        .overlay(alignment: .top) {
                            if let picture { Image(uiImage: picture).resizable().scaledToFill() } else {
                                ZStack {
                                    look.tile
                                    SiteIcon(url: tab.url, title: tab.displayTitle, size: 44, fetches: !browser.isPrivate(id))
                                }
                            }
                        }
                        .clipShape(shape)
                        .overlay(shape.strokeBorder(here ? look.accentText : look.line, lineWidth: here ? 3 : 1))
                        .contentShape(shape)
                }
                .buttonStyle(.press).accessibilityLabel(Text(verbatim: tab.displayTitle)).accessibilityAddTraits(here ? .isSelected : []).accessibilityIdentifier("grid-tab")
                .contextMenu { ForEach(browser.menu(for: id)) { MenuItems(entry: $0) } }
                .overlay(alignment: .topTrailing) {
                    if browser.canClose(id) {
                        Button { close() } label: {
                            Image(systemName: saved ? "minus" : "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 26, height: 26).background(.black.opacity(0.55), in: Circle()).target()
                        }
                        .buttonStyle(.press).accessibilityLabel("Close \(tab.displayTitle)").accessibilityIdentifier("grid-close")
                    }
                }
                HStack(spacing: 6) {
                    SiteIcon(url: tab.url, title: tab.displayTitle, size: 16, fetches: !browser.isPrivate(id))
                    Text(verbatim: tab.displayTitle).font(.footnote.weight(.medium)).foregroundStyle(look.text).lineLimit(1)
                }
                .accessibilityHidden(true)
            }
            // The page you came from has its picture a moment later.
            .task(id: browser.pictures.changes) { if let p = await browser.pictures.small(id, width: 400) { picture = p } }
            .transition(.scale(scale: 0.9).combined(with: .opacity))
        }
    }

    private func open(_ here: Bool) {
        if !here { browser.go(to: id) }
        browser.feel(.snap)
        browser.gridOpen = false
    }

    private func close() { withAnimation(Motion.move) { browser.close(id) } }
}

/// A menu entry with the ones inside it.
private struct MenuItems: View {
    var entry: MenuEntry
    var body: some View {
        if entry.children.isEmpty {
            Button(entry.title, systemImage: entry.symbol ?? "", role: entry.destructive ? .destructive : nil, action: entry.run)
        } else {
            Menu { ForEach(entry.children) { c in AnyView(MenuItems(entry: c)) } } label: { Label(entry.title, systemImage: entry.symbol ?? "") }
        }
    }
}

/// Two fingers that make a page smaller than it can get open the grid.
final class PinchToGrid: NSObject, UIGestureRecognizerDelegate {
    private unowned let page: Page
    private let pinch = UIPinchGestureRecognizer()
    private var done = false

    init(_ p: Page) {
        page = p
        super.init()
        pinch.addTarget(self, action: #selector(pinched))
        pinch.delegate = self
        pinch.cancelsTouchesInView = false
        pinch.delaysTouchesEnded = false
        p.web.addGestureRecognizer(pinch)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    /// Not where the page zooms by itself, such as a map, and not while there's zoom to take back first.
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        let s = page.web.scrollView
        done = false
        return page.browser?.config.mobile.tabGrid == true && page.id > 0 && page.picker == nil && s.zoomScale <= s.minimumZoomScale + 0.01
    }

    @objc private func pinched() {
        // The page's word on what's under the fingers can come after the pinch began.
        guard pinch.state == .changed, !done, pinch.scale < 0.7, (page.web as? PageWebView)?.swipe?.isFree == true else { return }
        done = true
        page.browser?.feel(.threshold)
        page.browser?.openGrid()
    }
}
#endif
