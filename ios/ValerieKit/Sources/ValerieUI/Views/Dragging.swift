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

    func dragBegan(_ id: TabID, fromPage: Bool) {
        Haptic.tap(config.mobile.haptics, .medium)
        (dragging, draggedFromPage) = (id, fromPage)
    }

    func dragEnded() { (dragging, draggedFromPage) = (nil, false) }

    /// A page dragged out of a pair into a list or the bar: the other page gets the room back.
    func leaveSplitIfDraggedOut(_ id: TabID) {
        guard draggedFromPage, let other = state.split(containing: id)?.first(where: { $0 != id }) else { return }
        endSplit(id, showing: other)
    }
}

// MARK: - Places to drop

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
        if !isSpace(info) { timer.start(0.6) { browser.go(toSpace: index) } }
    }

    func dropExited(info: DropInfo) {
        timer.stop()
        withAnimation(Motion.move) { if over == index { over = nil } }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: isSpace(info) || browser.dragging != nil ? .move : .copy) }

    func performDrop(info: DropInfo) -> Bool {
        timer.stop()
        over = nil
        if isSpace(info) {
            guard let from = moving else { return false }
            moving = nil
            withAnimation(Motion.move) { browser.edit { $0.moveSpace(from: from, to: index) } }
            Haptic.tap(browser.config.mobile.haptics)
        } else if let id = browser.dragging {
            browser.leaveSplitIfDraggedOut(id)
            guard let place = browser.state.place(of: id), place.space != index || place.section == .favorites else { return true }
            withAnimation(Motion.move) { browser.move(id, to: place.section == .favorites ? .pinned : place.section, in: index) }
        } else {
            let space = index
            browser.take(info.itemProviders(for: [.url, .plainText])) { browser.open($0, in: space, activate: false) }
        }
        return true
    }
}

/// The floating bar: hold a link over it and your tabs open, let go and it opens as a tab.
struct BarDrop: DropDelegate {
    static let types: [UTType] = [.valerieTab, .url, .plainText]
    var browser: Browser
    var timer: HoverTimer

    func dropEntered(info: DropInfo) { timer.start(0.4) { browser.showTabs(true) } }
    func dropExited(info: DropInfo) { timer.stop() }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: browser.dragging == nil ? .copy : .move) }

    func performDrop(info: DropInfo) -> Bool {
        timer.stop()
        if let id = browser.dragging { browser.leaveSplitIfDraggedOut(id) } else { browser.take(info.itemProviders(for: [.url, .plainText])) { browser.open($0) } }
        return true
    }
}

/// Lies over the page while you drag a tab, and shows which side it would take.
struct SplitDrop: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.layoutDirection) private var direction
    @State private var leading: Bool?

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: leading == true ? .leading : .trailing) {
                Color.clear
                if leading != nil {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(look.tint.opacity(0.22))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(look.tint, lineWidth: 2))
                        .frame(width: (g.size.width - StageLayout.gap) / 2)
                        .transition(.opacity)
                }
            }
            .contentShape(Rectangle())
            .onDrop(of: [.valerieTab], delegate: Sides(browser: browser, width: g.size.width, mirrored: direction == .rightToLeft, leading: $leading))
        }
        .accessibilityHidden(true)
    }

    private struct Sides: DropDelegate {
        var browser: Browser
        var width: CGFloat
        var mirrored: Bool
        @Binding var leading: Bool?

        func dropUpdated(info: DropInfo) -> DropProposal? {
            let side = (info.location.x < width / 2) != mirrored
            if leading != side { withAnimation(Motion.space) { leading = side } }
            return DropProposal(operation: .move)
        }

        func dropExited(info: DropInfo) { withAnimation(Motion.fade) { leading = nil } }

        func performDrop(info: DropInfo) -> Bool {
            let side = leading ?? true
            leading = nil
            guard let id = browser.dragging else { return false }
            browser.drop(id, leading: side)
            return true
        }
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

        func dragInteraction(_ i: UIDragInteraction, sessionWillBegin session: UIDragSession) { handle.browser.dragBegan(handle.id, fromPage: true) }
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

/// Pushes the sidebar away or pulls it back, with the page following your finger. The README says which touches it takes.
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

        private var sign: CGFloat { effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1 }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let l = layout, let bar = l.sidebar, let handle = l.handle, let toggle = l.toggle, let window,
                  browser.sheet == nil, browser.commandBar == nil, !browser.drawerOpen, browser.device.welcomed else { return false }
            var p = touch.location(in: window)
            if sign < 0 { p.x = window.bounds.width - p.x }
            guard p.y > l.page.minY, p.y < l.page.maxY, !toggle.contains(p) else { return false }
            if l.sidebarShows { return p.x > bar.maxX - 12 && p.x < l.page.minX + 22 }
            return p.x < l.page.minX + 24 && (p.y > handle.minY && p.y < handle.maxY || browser.activePage?.canGoBack != true)
        }

        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g === pan else { return super.gestureRecognizerShouldBegin(g) }
            let v = pan.velocity(in: window)
            return abs(v.x) > abs(v.y) && (layout?.sidebarShows == true ? v.x * sign < 0 : v.x * sign > 0)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { other is UIPanGestureRecognizer }

        @objc private func moved() {
            guard let bar = layout?.sidebar else { return }
            let travel = max(1, bar.width), dx = pan.translation(in: window).x * sign / travel
            switch pan.state {
            case .began:
                start = browser.sidebarPull ?? (browser.sidebarShown ? 1 : 0)
                browser.showTabs(false)
                browser.pullSidebar(start)
            case .changed: browser.pullSidebar(min(1, max(0, start + dx)))
            case .ended:
                let shown = min(1, max(0, start + dx)) + pan.velocity(in: window).x * sign / travel * 0.18 > 0.5
                if shown != browser.sidebarShown { Haptic.tap(browser.config.mobile.haptics) }
                browser.slideSidebar(to: shown)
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
#if canImport(UIKit)
import SwiftUI
import UniformTypeIdentifiers
import ValerieCore

extension UTType {
    /// A tab or folder on its way to another place in Valerie. Other apps get the link instead.
    static let valerieTab = UTType(exportedAs: "dev.valerie.tab")
    static let valerieSpace = UTType(exportedAs: "dev.valerie.space")
}

extension Browser {
    func dragItem(for id: TabID) -> UIDragItem {
        let p = state.tabs[id].flatMap { URL(string: $0.url) }.map { NSItemProvider(object: $0 as NSURL) } ?? NSItemProvider()
        p.suggestedName = state.tabs[id]?.displayTitle
        p.registerDataRepresentation(forTypeIdentifier: UTType.valerieTab.identifier, visibility: .ownProcess) { done in
            done(Data(), nil)
            return nil
        }
        let item = UIDragItem(itemProvider: p)
        item.localObject = id
        return item
    }

    func dragBegan(_ id: TabID, fromPage: Bool) {
        Haptic.tap(config.mobile.haptics, .medium)
        (dragging, draggedFromPage) = (id, fromPage)
    }

    func dragEnded() { (dragging, draggedFromPage) = (nil, false) }

    /// A page dragged out of a pair into a list or the bar: the other page gets the room back.
    func leaveSplitIfDraggedOut(_ id: TabID) {
        guard draggedFromPage, let other = state.split(containing: id)?.first(where: { $0 != id }) else { return }
        endSplit(id, showing: other)
    }
}

// MARK: - Places to drop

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
        if !isSpace(info) { timer.start(0.6) { browser.go(toSpace: index) } }
    }

    func dropExited(info: DropInfo) {
        timer.stop()
        withAnimation(Motion.move) { if over == index { over = nil } }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: isSpace(info) || browser.dragging != nil ? .move : .copy) }

    func performDrop(info: DropInfo) -> Bool {
        timer.stop()
        over = nil
        if isSpace(info) {
            guard let from = moving else { return false }
            moving = nil
            withAnimation(Motion.move) { browser.edit { $0.moveSpace(from: from, to: index) } }
            Haptic.tap(browser.config.mobile.haptics)
        } else if let id = browser.dragging {
            browser.leaveSplitIfDraggedOut(id)
            guard let place = browser.state.place(of: id), place.space != index || place.section == .favorites else { return true }
            withAnimation(Motion.move) { browser.move(id, to: place.section == .favorites ? .pinned : place.section, in: index) }
        } else {
            let space = index
            browser.take(info.itemProviders(for: [.url, .plainText])) { browser.open($0, in: space, activate: false) }
        }
        return true
    }
}

/// The floating bar: hold a link over it and your tabs open, let go and it opens as a tab.
struct BarDrop: DropDelegate {
    static let types: [UTType] = [.valerieTab, .url, .plainText]
    var browser: Browser
    var timer: HoverTimer

    func dropEntered(info: DropInfo) { timer.start(0.4) { browser.showTabs(true) } }
    func dropExited(info: DropInfo) { timer.stop() }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: browser.dragging == nil ? .copy : .move) }

    func performDrop(info: DropInfo) -> Bool {
        timer.stop()
        if let id = browser.dragging { browser.leaveSplitIfDraggedOut(id) } else { browser.take(info.itemProviders(for: [.url, .plainText])) { browser.open($0) } }
        return true
    }
}

/// Lies over the page while you drag a tab, and shows which side it would take.
struct SplitDrop: View {
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.layoutDirection) private var direction
    @State private var leading: Bool?

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: leading == true ? .leading : .trailing) {
                Color.clear
                if leading != nil {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(look.tint.opacity(0.22))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(look.tint, lineWidth: 2))
                        .frame(width: (g.size.width - StageLayout.gap) / 2)
                        .transition(.opacity)
                }
            }
            .contentShape(Rectangle())
            .onDrop(of: [.valerieTab], delegate: Sides(browser: browser, width: g.size.width, mirrored: direction == .rightToLeft, leading: $leading))
        }
        .accessibilityHidden(true)
    }

    private struct Sides: DropDelegate {
        var browser: Browser
        var width: CGFloat
        var mirrored: Bool
        @Binding var leading: Bool?

        func dropUpdated(info: DropInfo) -> DropProposal? {
            let side = (info.location.x < width / 2) != mirrored
            if leading != side { withAnimation(Motion.space) { leading = side } }
            return DropProposal(operation: .move)
        }

        func dropExited(info: DropInfo) { withAnimation(Motion.fade) { leading = nil } }

        func performDrop(info: DropInfo) -> Bool {
            let side = leading ?? true
            leading = nil
            guard let id = browser.dragging else { return false }
            browser.drop(id, leading: side)
            return true
        }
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

        func dragInteraction(_ i: UIDragInteraction, sessionWillBegin session: UIDragSession) { handle.browser.dragBegan(handle.id, fromPage: true) }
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

/// Pushes the sidebar away or pulls it back, with the page following your finger. The README says which touches it takes.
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

        private var sign: CGFloat { effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1 }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let l = layout, let bar = l.sidebar, let handle = l.handle, let toggle = l.toggle, let window,
                  browser.sheet == nil, browser.commandBar == nil, !browser.drawerOpen, browser.device.welcomed else { return false }
            var p = touch.location(in: window)
            if sign < 0 { p.x = window.bounds.width - p.x }
            guard p.y > l.page.minY, p.y < l.page.maxY, !toggle.contains(p) else { return false }
            if l.sidebarShows { return p.x > bar.maxX - 12 && p.x < l.page.minX + 22 }
            return p.x < l.page.minX + 24 && (p.y > handle.minY && p.y < handle.maxY || browser.activePage?.canGoBack != true)
        }

        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g === pan else { return super.gestureRecognizerShouldBegin(g) }
            let v = pan.velocity(in: window)
            return abs(v.x) > abs(v.y) && (layout?.sidebarShows == true ? v.x * sign < 0 : v.x * sign > 0)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { other is UIPanGestureRecognizer }

        @objc private func moved() {
            guard let bar = layout?.sidebar else { return }
            let travel = max(1, bar.width), dx = pan.translation(in: window).x * sign / travel
            switch pan.state {
            case .began:
                start = browser.sidebarPull ?? (browser.sidebarShown ? 1 : 0)
                browser.showTabs(false)
                browser.pullSidebar(start)
            case .changed: browser.pullSidebar(min(1, max(0, start + dx)))
            case .ended:
                let shown = min(1, max(0, start + dx)) + pan.velocity(in: window).x * sign / travel * 0.18 > 0.5
                if shown != browser.sidebarShown { Haptic.tap(browser.config.mobile.haptics) }
                browser.slideSidebar(to: shown)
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
