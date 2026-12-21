#if canImport(UIKit)
import SwiftUI
import UniformTypeIdentifiers
import ValerieCore

extension UTType {
    /// A tab or folder on its way to another place in Valerie.
    static let valerieTab = UTType(exportedAs: "dev.valerie.tab")
    static let valerieSpace = UTType(exportedAs: "dev.valerie.space")
}

extension Browser {
    func dragItem(for id: TabID) -> UIDragItem {
        // Nothing for other apps: an iPad opens Safari beside Valerie when an address, even as text, comes near the
        // screen's edge, where the sidebar is.
        let p = NSItemProvider()
        p.suggestedName = state.tabs[id]?.displayTitle
        p.registerDataRepresentation(forTypeIdentifier: UTType.valerieTab.identifier, visibility: .ownProcess) { done in
            done(Data(), nil)
            return nil
        }
        let item = UIDragItem(itemProvider: p)
        item.localObject = id
        return item
    }

    func dragBegan(_ id: TabID, _ session: any UIDragSession, from source: AnyObject, fromPage: Bool) {
        endWait()
        settleList()
        // A tab in a list or on the start page was felt as it lifted.
        if fromPage { feel(.lift) }
        (dragging, draggedFromPage) = (id, fromPage)
        (dragSession, dragSource) = (session, source)
    }

    func dragEnded() {
        (dragging, draggedFromPage) = (nil, false)
        (dragSession, dragSource) = (nil, nil)
    }

    /// Nobody said that the drag is over, but it is. Asked whenever a finger comes down: swipes and scrolling wait for its end.
    func endLostDrag() { if dragging != nil, dragSession == nil { dragEnded() } }

    /// A page dragged out of a pair into a list or the bar: the other page gets the room back.
    func leaveSplitIfDraggedOut(_ id: TabID) {
        guard draggedFromPage, let other = state.split(containing: id)?.first(where: { $0 != id }) else { return }
        endSplit(id, showing: other)
    }
}

// MARK: - Places to drop

extension Browser {
    /// While you drag, a space with nothing pinned offers a place to pin, and one with nothing saved a place to keep.
    func offers(_ place: TabPlace, in space: Int) -> Bool {
        guard let id = dragging, state.spaces.indices.contains(space), state.spaces[space].kind != .private else { return false }
        return place == .pinned ? state.tabs[id] != nil && state.tiles(in: space).isEmpty : state.savedRows(in: space).isEmpty
    }
}

/// What a free place to drop looks like: dashed, and filled while a drag would land there.
struct DropOutline: ViewModifier {
    var target: Bool
    var radius: CGFloat = 11
    @Environment(\.look) private var look

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.foregroundStyle(target ? look.accentText : look.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { if target { shape.fill(look.active) } }
            .overlay(shape.strokeBorder(target ? look.accentText : look.dim.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: target ? [] : [5, 4])))
    }
}

/// Turns something into a place to drop while you drag. It takes exactly the room that's there, so nothing you're aiming at moves away.
struct BecomesPlace: ViewModifier {
    var place: TabPlace
    var space: Int
    var target: Bool
    var on = true
    @Environment(Browser.self) private var browser

    func body(content: Content) -> some View {
        let offers = on && browser.offers(place, in: space)
        content.opacity(offers ? 0 : 1).overlay {
            if offers {
                Label(place == .pinned ? "Drop to pin" : "Drop to keep", systemImage: place == .pinned ? "pin" : "tray.full")
                    .font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.5)
                    .modifier(DropOutline(target: target)).padding(.vertical, 1).transition(.opacity)
            }
        }
        .animation(Motion.fade, value: offers)
    }
}

/// A sidebar's list has no line with the space's name, so there the address above it is the place to pin.
struct PinDrop: ViewModifier {
    @Environment(Browser.self) private var browser
    @State private var over = false

    func body(content: Content) -> some View {
        let space = browser.state.activeSpace, on = !browser.drawerOpen && !browser.config.mobile.sidebarSpaceName
        content.modifier(BecomesPlace(place: .pinned, space: space, target: over, on: on))
            .overlay { if on && browser.offers(.pinned, in: space) { Color.clear.contentShape(Rectangle()).onDrop(of: [.valerieTab], delegate: Pin(browser: browser, over: $over)) } }
    }

    private struct Pin: DropDelegate {
        var browser: Browser
        @Binding var over: Bool
        func dropEntered(info: DropInfo) {
            browser.feel(.snap)
            over = true
        }
        func dropExited(info: DropInfo) { over = false }
        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
        func performDrop(info: DropInfo) -> Bool {
            over = false
            guard let id = browser.dragging else { return false }
            browser.feel(.drop)
            browser.leaveSplitIfDraggedOut(id)
            let space = browser.state.activeSpace
            withAnimation(Motion.move) { browser.move(id) { $0.move(id, to: .pinned, in: space) } }
            browser.dragEnded()
            return true
        }
    }
}

/// Something happens when you hold a drag over a place for a moment.
final class HoverTimer {
    private var task: Task<Void, Never>?
    func start(_ seconds: Double, _ run: @escaping @MainActor () -> Void) {
        task?.cancel()
        task = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { run() }
        }
    }
    func stop() { task?.cancel() }
}

/// A space's icon: hold a tab over it to go there, let go to move the tab there, or drag the icons themselves into order.
struct SpaceDrop: DropDelegate {
    static let types: [UTType] = [.valerieTab, .valerieSpace, .url, .plainText]
    var index: Int
    var browser: Browser
    var timer: HoverTimer
    @Binding var moving: Int?
    @Binding var over: Int?

    private func isSpace(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [.valerieSpace]) }

    func validateDrop(info: DropInfo) -> Bool {
        guard browser.state.spaces.indices.contains(index) else { return false }
        return browser.state.spaces[index].kind != .private
    }

    func dropEntered(info: DropInfo) {
        withAnimation(Motion.move) { over = index }
        browser.overSpaces = true
        if !isSpace(info) || moving != index { browser.feel(.snap) }
        if !isSpace(info) { timer.start(0.6) { browser.go(toSpace: index) } }
    }

    func dropExited(info: DropInfo) {
        timer.stop()
        // The next icon may have taken over already.
        guard over == index else { return }
        withAnimation(Motion.move) { over = nil }
        browser.overSpaces = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: isSpace(info) || browser.dragging != nil ? .move : .copy) }

    func performDrop(info: DropInfo) -> Bool {
        timer.stop()
        over = nil
        browser.overSpaces = false
        if isSpace(info) {
            guard let from = moving else { return false }
            moving = nil
            withAnimation(Motion.move) { browser.edit { $0.moveSpace(from: from, to: index) } }
            browser.feel(.drop)
        } else if let id = browser.dragging {
            browser.feel(.drop)
            browser.leaveSplitIfDraggedOut(id)
            // The list it came from may not be told: you can be in another space by now.
            defer { browser.dragEnded() }
            guard let place = browser.state.place(of: id), place.space != index || place.section == .favorites else { return true }
            withAnimation(Motion.move) { browser.move(id, to: place.section == .favorites ? .pinned : place.section, in: index) }
        } else {
            let space = index
            browser.take(info.itemProviders(for: [.url, .plainText])) { browser.open($0, in: space, activate: false) }
        }
        return true
    }
}

/// The controls: hold a link over them and your tabs open, let go and it opens as a tab.
struct BarDrop: DropDelegate {
    static let types: [UTType] = [.valerieTab, .url, .plainText]
    var browser: Browser
    var timer: HoverTimer
    var showTabs: @MainActor () -> Void

    func dropEntered(info: DropInfo) {
        timer.start(0.4) {
            browser.feel(.snap)
            showTabs()
        }
    }
    func dropExited(info: DropInfo) { timer.stop() }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: browser.dragging == nil ? .copy : .move) }

    func performDrop(info: DropInfo) -> Bool {
        timer.stop()
        if let id = browser.dragging { browser.feel(.drop); browser.leaveSplitIfDraggedOut(id); browser.dragEnded() } else { browser.take(info.itemProviders(for: [.url, .plainText])) { browser.open($0) } }
        return true
    }
}

/// Lies over the page while you drag a tab, and shows which side it would take. UIKit, because that asks for each touch whether there's
/// a drag: SwiftUI can draw the old answer once more as the drag ends and never ask again, and then the pages take no touches.
struct SplitDrop: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @State private var leading: Bool?
    /// The side the highlight was last on, kept while it fades away so it doesn't slide across as it goes.
    @State private var shownSide = true

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: shownSide ? .leading : .trailing) {
                Color.clear
                if leading != nil {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(look.tint.opacity(0.22))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(look.tint, lineWidth: 2))
                        .frame(width: (g.size.width - StageLayout.gap) / 2)
                        .transition(.opacity)
                }
            }
        }
        .allowsHitTesting(false)
        .overlay { Sides(browser: browser, over: over) }
        .accessibilityHidden(true)
    }

    private func over(_ side: Bool?) {
        guard leading != side else { return }
        guard let side else { return withAnimation(Motion.fade) { leading = nil } }
        // Picked up from the page itself, it's over a side right away.
        if leading != nil || !browser.draggedFromPage { browser.feel(.snap) }
        withAnimation(Motion.space) { (leading, shownSide) = (side, side) }
    }

    private struct Sides: UIViewRepresentable {
        var browser: Browser
        var over: (Bool?) -> Void

        func makeUIView(context: Context) -> Area { Area(browser) }
        func updateUIView(_ v: Area, context: Context) { v.over = over }
    }

    private final class Area: UIView, UIDropInteractionDelegate {
        private let browser: Browser
        var over: (Bool?) -> Void = { _ in }

        init(_ b: Browser) {
            browser = b
            super.init(frame: .zero)
            addInteraction(UIDropInteraction(delegate: self))
        }

        required init?(coder: NSCoder) { nil }

        /// A tab that can open beside the page. The only one on screen can't.
        private var carried: TabID? { browser.dragging.flatMap { browser.state.tabs[$0] != nil && browser.visible != [$0] ? $0 : nil } }

        override func point(inside p: CGPoint, with event: UIEvent?) -> Bool { carried != nil && super.point(inside: p, with: event) }

        func dropInteraction(_ i: UIDropInteraction, canHandle session: any UIDropSession) -> Bool { carried != nil }

        func dropInteraction(_ i: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal {
            over(leads(session))
            return UIDropProposal(operation: .move)
        }

        func dropInteraction(_ i: UIDropInteraction, sessionDidExit session: any UIDropSession) { over(nil) }
        func dropInteraction(_ i: UIDropInteraction, sessionDidEnd session: any UIDropSession) { over(nil) }

        func dropInteraction(_ i: UIDropInteraction, performDrop session: any UIDropSession) {
            let side = leads(session)
            over(nil)
            guard let id = carried else { return }
            browser.drop(id, leading: side)
            browser.dragEnded()
        }

        private func leads(_ session: any UIDropSession) -> Bool { (session.location(in: self).x < bounds.midX) == (effectiveUserInterfaceLayoutDirection == .leftToRight) }
    }
}

// MARK: - Things to drag

/// The handle at the top of each page of a pair: tap it for its menu, or drag the page away by it. UIKit, because SwiftUI
/// doesn't say when a drag was cancelled.
struct PageHandle: UIViewRepresentable {
    var id: TabID
    var browser: Browser
    var look: Theme
    var tapped: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        let drag = UIDragInteraction(delegate: context.coordinator)
        drag.isEnabled = true
        v.addInteraction(drag)
        v.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap)))
        return v
    }

    func updateUIView(_ v: UIView, context: Context) { context.coordinator.handle = self }

    final class Coordinator: NSObject, UIDragInteractionDelegate {
        var handle: PageHandle
        init(_ h: PageHandle) { handle = h }
        @objc func tap() { handle.tapped() }

        func dragInteraction(_ i: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] { [handle.browser.dragItem(for: handle.id)] }

        func dragInteraction(_ i: UIDragInteraction, previewForLifting item: UIDragItem, session: UIDragSession) -> UITargetedDragPreview? {
            guard let v = i.view, v.window != nil else { return nil }
            let tab = handle.browser.state.tabs[handle.id]
            let r = ImageRenderer(content: DragChip(icon: handle.browser.icons.icon(tab?.url ?? "", fetches: false), title: tab?.displayTitle ?? "", look: handle.look))
            r.scale = v.traitCollection.displayScale
            guard let image = r.uiImage else { return nil }
            let p = UIDragPreviewParameters()
            p.backgroundColor = .clear
            p.visiblePath = UIBezierPath(roundedRect: CGRect(origin: .zero, size: image.size), cornerRadius: 12)
            return UITargetedDragPreview(view: UIImageView(image: image), parameters: p, target: UIDragPreviewTarget(container: v, center: CGPoint(x: v.bounds.midX, y: v.bounds.midY)))
        }

        func dragInteraction(_ i: UIDragInteraction, sessionWillBegin session: UIDragSession) { handle.browser.dragBegan(handle.id, session, from: self, fromPage: true) }
        func dragInteraction(_ i: UIDragInteraction, session: UIDragSession, didEndWith operation: UIDropOperation) { handle.browser.dragEnded() }
    }
}

private struct DragChip: View {
    var icon: UIImage?
    var title: String
    var look: Theme
    var body: some View {
        HStack(spacing: 10) {
            if let icon { Image(uiImage: icon).resizable().frame(width: 20, height: 20).clipShape(RoundedRectangle(cornerRadius: 5)) }
            Text(verbatim: title).font(.subheadline).foregroundStyle(look.text).lineLimit(1)
        }
        .padding(.horizontal, 14).frame(minHeight: 44).frame(maxWidth: 260)
        .background(Color(look.bg1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - The sidebar's edge

/// Pushes the sidebar away or pulls it back, under your finger all the way. The README says which touches it takes.
struct SidebarPull: UIViewRepresentable {
    var layout: StageLayout
    var browser: Browser

    func makeUIView(context: Context) -> Anchor { Anchor(browser) }
    func updateUIView(_ v: Anchor, context: Context) { v.layout = layout }
    static func dismantleUIView(_ v: Anchor, coordinator: ()) { v.detach() }

    /// Takes no touches itself: its recognizer sits on the window, so a tap near the edge still reaches the page.
    final class Anchor: UIView, UIGestureRecognizerDelegate {
        private let browser: Browser
        private let pan = UIPanGestureRecognizer()
        private var start: CGFloat = 0
        /// Where the finger came down: the recognizer's own distance leaves out whatever happened before it was sure.
        private var landed: CGFloat = 0
        /// It came down on blank space in the list, which is the spaces' too.
        private var onBlank = false
        var layout: StageLayout?

        init(_ b: Browser) {
            browser = b
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            pan.addTarget(self, action: #selector(moved))
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            window?.addGestureRecognizer(pan)
        }

        func detach() { pan.view?.removeGestureRecognizer(pan) }

        private var mirrored: Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }
        private var trailing: Bool { layout?.sidebarEdge == .trailing }
        /// Which way on the screen brings the sidebar in.
        private var sign: CGFloat { mirrored == trailing ? 1 : -1 }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let l = layout, let bar = l.sidebar, let handle = l.handle, let window,
                  browser.sheet == nil, browser.commandBar == nil, !browser.drawerOpen, browser.device.welcomed else { return false }
            var p = touch.location(in: window)
            if pan.numberOfTouches == 0 { landed = p.x }
            if mirrored { p.x = window.bounds.width - p.x }
            guard p.y > l.page.minY, p.y < l.page.maxY, l.toggle?.contains(p) != true, l.bar?.contains(p) != true else { return false }
            if browser.sidebarSlides {
                // Caught on its way: anywhere on it, or just beside it.
                let gone = (1 - browser.sidebarStart) * l.travel
                onBlank = false
                return trailing ? p.x > bar.minX + gone - 22 : p.x < bar.maxX - gone + 22
            }
            if l.sidebarShows {
                let edge = trailing ? p.x > l.page.maxX - 22 && p.x < bar.minX + l.rows.leading : p.x > bar.maxX - l.rows.trailing && p.x < l.page.minX + 22
                onBlank = !edge && browser.sidebarAtControls && changesSpace(touch)
                return edge || onBlank
            }
            onBlank = false
            // At the edge of the screen the page swipes back or forward, so there the sidebar only takes the grip.
            let page = browser.activePage, steps = l.strip == 0 && (trailing ? page?.canGoForward : page?.canGoBack) == true
            return (trailing ? p.x > handle.maxX - 24 : p.x < handle.minX + 24) && (!steps || p.y > handle.minY && p.y < handle.maxY)
        }

        /// Whether a sideways swipe there may change space. So never on a tab.
        private func changesSpace(_ touch: UITouch) -> Bool {
            var v = touch.view
            while let here = v {
                if let list = here as? TabList { return list.changesSpace(at: touch.location(in: list)) }
                v = here.superview
            }
            return false
        }

        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g === pan else { return super.gestureRecognizerShouldBegin(g) }
            let v = pan.velocity(in: window)
            // Decided once, as it starts: a finger that turns back goes on with what it began.
            if onBlank, !browser.blankMovesSidebar(next: (v.x < 0) != mirrored) { return false }
            return browser.dragging == nil && abs(v.x) > abs(v.y) * (browser.sidebarAtControls ? 1.2 : 1) && (browser.sidebarSlides || (layout?.sidebarShows == true ? v.x * sign < 0 : v.x * sign > 0))
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { other is UIPanGestureRecognizer }

        @objc private func moved() {
            guard let l = layout, l.sidebar != nil else { return }
            let travel = max(1, l.travel), at = browser.sidebarAtControls, by = (at ? pan.location(in: window).x - landed : pan.translation(in: window).x) * sign
            func opens(_ speed: CGFloat) -> Bool {
                at ? StageLayout.sidebarOpens(from: start, by: by, speed: speed, width: travel, room: StageLayout.swipeRoom)
                    : StageLayout.opens(at: min(1, max(0, start + by / travel)) * travel, speed: speed, of: travel)
            }
            switch pan.state {
            case .began:
                start = browser.sidebarStart
                browser.showTabs(false)
                browser.feelSoon(.threshold)
                browser.pullSidebar(start)
            case .changed: browser.pullSidebar(min(1, max(0, start + by / travel)), shows: opens(0))
            case .ended:
                let speed = pan.velocity(in: window).x * sign
                browser.slideSidebar(to: opens(speed), speed: speed / travel)
            case .cancelled, .failed: browser.slideSidebar(to: browser.sidebarShown)
            default: break
            }
        }
    }
}

/// The strip between a page's card and the edge of the screen. Its touches go to the page, so swiping back or forward
/// from the very edge works there too.
struct PageEdge: UIViewRepresentable {
    var page: UIView?

    func makeUIView(context: Context) -> Strip { Strip() }
    func updateUIView(_ v: Strip, context: Context) { v.page = page }

    final class Strip: UIView {
        weak var page: UIView?
        override func hitTest(_ p: CGPoint, with event: UIEvent?) -> UIView? { super.hitTest(p, with: event) == nil ? nil : page }
    }
}
#endif
