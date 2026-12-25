#if canImport(UIKit)
import SwiftUI
import ValerieCore
import VisionKit

/// The Mobile space's own start page, built from the bottom up for one hand: big sites by the bar, then what's open on
/// your computer.
struct Launcher: View {
    var space: Int
    var covered: CGFloat
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dynamicTypeSize) private var type
    /// The tiles' order while one is on its way.
    @State private var order: [TabID]?
    @State private var grid = CGRect.zero
    @State private var overBin = false
    /// What a message over the bar takes, so that it never covers a tile.
    @ScaledMetric private var message: CGFloat = 60

    var body: some View {
        let tiles = order ?? browser.state.tiles(in: space), closed = browser.closedShown.prefix(3)
        let bottom = covered + 12 + (browser.toast == nil ? 0 : covered == 0 ? message + 12 : message)
        GeometryReader { g in
            // Just above the tiles, where nothing else is while one moves.
            let bin = CGRect(x: 20, y: max(8, grid.minY - 66), width: max(0, g.size.width - 40), height: 50)
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    Spacer(minLength: 12)
                    Group {
                        if !closed.isEmpty {
                            Shelf(title: String(localized: "Recently closed")) {
                                VStack(spacing: 0) {
                                    ForEach(closed) { c in
                                        Button { browser.reopen(c.id) } label: {
                                            HStack(spacing: 12) {
                                                SiteIcon(url: c.tab.url, title: c.tab.displayTitle, size: 22)
                                                Text(verbatim: c.tab.title.isEmpty ? c.tab.savedName : c.tab.displayTitle).font(.subheadline).lineLimit(1)
                                                Spacer(minLength: 0)
                                                Text(verbatim: Routing.site(c.tab.url)).font(.caption).foregroundStyle(look.dim).lineLimit(1)
                                            }
                                            .frame(minHeight: 44).contentShape(Rectangle())
                                        }
                                    }
                                }
                                .padding(.horizontal, 20)
                            }
                        }
                        ForEach(devices(), id: \.name) { d in
                            Shelf(title: String(localized: "From \(d.name)")) {
                                ScrollView(.horizontal) {
                                    HStack(spacing: 10) { ForEach(Array(d.tabs.enumerated()), id: \.offset) { RemoteCard(tab: $1) } }.padding(.horizontal, 20)
                                }
                                .scrollIndicators(.hidden)
                            }
                        }
                    }
                    .opacity(order == nil ? 1 : 0)
                    let jobs = browser.agents.shownJobs
                    if !jobs.isEmpty {
                        let from = Set(jobs.map(\.from))
                        Shelf(title: from.count == 1 && from.first?.isEmpty == false ? String(localized: "Working on \(from.first ?? "")") : String(localized: "Working on your computers")) {
                            ScrollView(.horizontal) { HStack(spacing: 10) { ForEach(jobs) { WorkCard(job: $0) } }.padding(.horizontal, 20) }.scrollIndicators(.hidden)
                        }
                        .opacity(order == nil ? 1 : 0).transition(.scale(scale: 0.94, anchor: .bottom).combined(with: .opacity))
                    }
                    OwnStart().opacity(order == nil ? 1 : 0)
                    let columns = type.isAccessibilitySize ? 2 : g.size.width > 560 ? 6 : 3
                    if !tiles.isEmpty {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns), spacing: 10) {
                            ForEach(tiles, id: \.self) { BigTile(id: $0) }
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("launcher")) } action: { grid = $0 }
                        .padding(.horizontal, 20)
                    }
                    let buttons = browser.config.mobile.spaceButtons
                    if buttons || covered == 0 {
                        VStack(spacing: 10) {
                            if buttons { QuickActions() }
                            // Where the bar at the bottom isn't the search field, the page has its own, in reach of your thumb.
                            if covered == 0 { SearchField() }
                        }
                        .padding(.horizontal, 20)
                    }
                }
                .frame(minHeight: max(0, g.size.height - bottom), alignment: .bottom)
                .padding(.bottom, bottom)
            }
            .overlay(alignment: .top) {
                if order != nil {
                    RemoveHere(over: overBin).frame(height: bin.height).padding(.horizontal, bin.minX).offset(y: bin.minY).allowsHitTesting(false).transition(.opacity)
                }
            }
            .animation(Motion.move, value: browser.toast)
            .scrollIndicators(.hidden).defaultScrollAnchor(.bottom).scrollBounceBehavior(.basedOnSize)
            .coordinateSpace(.named("launcher"))
            .onDrop(of: [.valerieTab], delegate: Arrange(browser: browser, space: space, grid: grid, bin: bin, order: $order, overBin: $overBin,
                                                         columns: type.isAccessibilitySize ? 2 : g.size.width > 560 ? 6 : 3))
        }
        .buttonStyle(.press).foregroundStyle(look.text)
        // Let go outside, or called off: everything is where it was.
        .onChange(of: browser.dragging) { _, now in if now == nil { withAnimation(Motion.move) { (order, overBin) = (nil, false) } } }
    }

    private func devices() -> [(name: String, tabs: [SyncedTab])] {
        var out: [(name: String, tabs: [SyncedTab])] = []
        // One that an agent works on has its card below.
        let worked = Set(browser.agents.shownJobs.map(\.url))
        for (device, tab) in browser.fromOtherDevices.prefix(24) where !worked.contains(tab.url) {
            if let i = out.firstIndex(where: { $0.name == device }) { out[i].tabs.append(tab) } else { out.append((device, [tab])) }
        }
        return Array(out.prefix(2))
    }
}

private struct Shelf<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content
    @Environment(\.look) private var look
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title).font(.footnote.weight(.semibold)).foregroundStyle(look.dim).padding(.horizontal, 20).accessibilityAddTraits(.isHeader)
            content
        }
    }
}

private struct RemoteCard: View {
    var tab: SyncedTab
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        Button { browser.open(tab.url, title: tab.title) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    SiteIcon(url: tab.url, title: tab.title, size: 18)
                    Text(verbatim: Routing.site(tab.url)).font(.caption).foregroundStyle(look.dim).lineLimit(1)
                }
                Text(verbatim: tab.title.isEmpty ? Routing.site(tab.url) : tab.title).font(.subheadline.weight(.medium)).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            }
            .padding(13).frame(width: 176, alignment: .leading)
            .background(look.tile, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .accessibilityElement(children: .combine)
    }
}

/// A tile on its way over the start page: the others make room, and a place to remove it shows above them.
private struct Arrange: DropDelegate {
    var browser: Browser
    var space: Int
    var grid: CGRect
    var bin: CGRect
    @Binding var order: [TabID]?
    @Binding var overBin: Bool
    var columns: Int

    func validateDrop(info: DropInfo) -> Bool { browser.dragging.map { browser.state.tiles(in: space).contains($0) } ?? false }

    func dropEntered(info: DropInfo) {
        if order == nil { withAnimation(Motion.move) { order = browser.state.tiles(in: space) } }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let p = info.location, over = bin.insetBy(dx: -20, dy: -6).contains(p)
        if over != overBin {
            withAnimation(Motion.fade) { overBin = over }
            if over { browser.feel(.threshold) }
        }
        guard !over, let id = browser.dragging, var now = order, let from = now.firstIndex(of: id),
              let to = BrowserState.tileSlot(at: p, in: grid, columns: columns, count: now.count, mirrored: UIView.userInterfaceLayoutDirection(for: .unspecified) == .rightToLeft), to != from else { return DropProposal(operation: .move) }
        now.remove(at: from)
        now.insert(id, at: to)
        browser.feel(.snap)
        withAnimation(Motion.move) { order = now }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { withAnimation(Motion.move) { (order, overBin) = (nil, false) } }

    func performDrop(info: DropInfo) -> Bool {
        guard let id = browser.dragging, let now = order, let at = now.firstIndex(of: id) else { return false }
        withAnimation(Motion.move) {
            if overBin {
                browser.remove(id)
            } else {
                if now != browser.state.tiles(in: space) { browser.edit { $0.move(id, before: at + 1 < now.count ? now[at + 1] : nil, in: .pinned, space: space) } }
                browser.feel(.drop)
            }
            (order, overBin) = (nil, false)
        }
        return true
    }
}

private struct RemoveHere: View {
    var over: Bool
    @Environment(\.look) private var look
    var body: some View {
        Label("Remove", systemImage: "trash").font(.body.weight(.semibold)).foregroundStyle(over ? look.onAccent : look.text)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(over ? look.tint : .clear, in: Capsule()).glass(Capsule(), look: look)
            .accessibilityIdentifier("remove-here")
    }
}

private struct SearchField: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        Button { browser.commandBar = .newTab } label: {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .semibold))
                Text("Search or go to a site").font(.body).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .foregroundStyle(look.dim).padding(.horizontal, 20).frame(maxWidth: .infinity, minHeight: 54)
            .background(look.tile, in: Capsule()).overlay(Capsule().strokeBorder(look.line, lineWidth: 1)).contentShape(Capsule())
        }
        .accessibilityIdentifier("start-search")
    }
}

private struct BigTile: View {
    var id: TabID
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var pressed = false

    var body: some View {
        let pressed = pressed || browser.waiting == id
        if let tab = browser.state.tabs[id] {
            Button { browser.go(to: id) } label: {
                VStack(spacing: 7) {
                    SiteIcon(url: tab.savedURL, title: tab.displayTitle, size: 40)
                    // Two pages of one site need room to tell them apart.
                    Text(verbatim: tab.savedName).font(.caption.weight(.medium)).lineLimit(2).multilineTextAlignment(.center)
                }
                .padding(.horizontal, 6).padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 92, maxHeight: .infinity)
                .background(look.tile, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
            .accessibilityElement(children: .combine).accessibilityIdentifier("tile")
            .accessibilityAction(named: "Move earlier") { withAnimation(Motion.move) { browser.edit { $0.nudge(id, by: -1) } } }
            .accessibilityAction(named: "Move later") { withAnimation(Motion.move) { browser.edit { $0.nudge(id, by: 1) } } }
            .accessibilityAction(named: "Remove") { withAnimation(Motion.move) { browser.remove(id) } }
            .scaleEffect(pressed ? 0.96 : 1).opacity(browser.dragging == id ? 0.35 : pressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.14), value: pressed)
            .overlay { TileTouch(id: id, browser: browser, pressed: $pressed).accessibilityHidden(true) }
        }
    }
}

/// Tap, hold for the menu, or hold and drag. UIKit, because SwiftUI doesn't say when a drag was called off.
private struct TileTouch: UIViewRepresentable {
    var id: TabID
    var browser: Browser
    @Binding var pressed: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIControl {
        let v = UIControl(), c = context.coordinator
        v.addAction(UIAction { [weak c, weak v] _ in c.map { $0.tile.browser.tap($0.tile.id, in: v.map { $0.convert($0.bounds, to: nil) }, startPage: true) } }, for: .touchUpInside)
        v.addAction(UIAction { [weak c] _ in c?.tile.pressed = true }, for: [.touchDown, .touchDragEnter])
        v.addAction(UIAction { [weak c] _ in c?.tile.pressed = false }, for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        let drag = UIDragInteraction(delegate: c)
        drag.isEnabled = true
        v.addInteraction(drag)
        v.addInteraction(UIContextMenuInteraction(delegate: c))
        c.holdMenu = HoldMenu(on: v, browser: { [unowned c] in c.tile.browser }, endLift: { [unowned drag] in
            drag.isEnabled = false
            drag.isEnabled = true
        }) { [unowned v, unowned c] _ in (v.bounds, { c.tile.browser.tileMenu(for: c.tile.id) }) }
        return v
    }

    func updateUIView(_ v: UIControl, context: Context) { context.coordinator.tile = self }

    final class Coordinator: NSObject, UIDragInteractionDelegate, UIContextMenuInteractionDelegate {
        var tile: TileTouch
        var holdMenu: HoldMenu?
        init(_ t: TileTouch) { tile = t }

        /// A picture of the tile itself: the control that takes the touches is empty.
        private func lifted(_ v: UIView?) -> UITargetedDragPreview? {
            guard let v, v.window != nil, let root = v.window, let shot = root.resizableSnapshotView(from: v.convert(v.bounds, to: root), afterScreenUpdates: false, withCapInsets: .zero) else { return nil }
            let p = UIDragPreviewParameters()
            p.backgroundColor = .clear
            p.visiblePath = UIBezierPath(roundedRect: shot.bounds, cornerRadius: 22)
            return UITargetedDragPreview(view: shot, parameters: p, target: UIDragPreviewTarget(container: v, center: CGPoint(x: v.bounds.midX, y: v.bounds.midY)))
        }

        func dragInteraction(_ i: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
            tile.browser.feel(.lift)
            return [tile.browser.dragItem(for: tile.id)]
        }
        func dragInteraction(_ i: UIDragInteraction, previewForLifting item: UIDragItem, session: UIDragSession) -> UITargetedDragPreview? { lifted(i.view) }
        func dragInteraction(_ i: UIDragInteraction, sessionWillBegin session: UIDragSession) { tile.browser.dragBegan(tile.id, session, from: self, fromPage: false) }
        func dragInteraction(_ i: UIDragInteraction, session: UIDragSession, didEndWith operation: UIDropOperation) { tile.browser.dragEnded() }

        func contextMenuInteraction(_ i: UIContextMenuInteraction, configurationForMenuAtLocation p: CGPoint) -> UIContextMenuConfiguration? {
            if holdMenu?.waits == true { return nil }
            let t = tile
            return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: t.browser.tileMenu(for: t.id).map(\.element)) })
        }

        func contextMenuInteraction(_ i: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? { lifted(i.view) }
    }
}

extension Browser {
    /// A tile's menu: what any saved tab has, with one plain way to take it off the start page.
    func tileMenu(for id: TabID) -> [MenuEntry] {
        menu(for: id).compactMap { e in
            switch e.key {
            case "Unpin (no longer saved)": return nil
            case "Close and Remove from Sidebar":
                var r = e
                r.title = String(localized: "Remove")
                return r
            default: return e
            }
        } + changeThis("the tiles on the start page of the space \(space.name)")
    }
}

private struct QuickActions: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        HStack(spacing: 10) {
            if DataScannerViewController.isSupported {
                action("Scan", "qrcode.viewfinder", "Scan a QR code") { browser.sheet = .scanner }
            }
            // The system's own paste button, so there's no "allow paste" question.
            PasteButton(payloadType: String.self) { texts in
                if let t = texts.first?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { Task { browser.go(String(t.prefix(2000)), newTab: true) } }
            }
            .buttonBorderShape(.capsule).controlSize(.large).tint(look.pasteTint).labelStyle(.titleAndIcon).frame(maxWidth: .infinity)
            action("Speak", "mic", "Search by voice") { browser.sheet = .voice }
        }
    }

    private func action(_ title: LocalizedStringKey, _ symbol: String, _ label: LocalizedStringKey, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: symbol).font(.body.weight(.medium)).lineLimit(1).frame(maxWidth: .infinity, minHeight: 50)
                .background(look.tile, in: Capsule())
        }
        .accessibilityLabel(label)
    }
}
#endif
