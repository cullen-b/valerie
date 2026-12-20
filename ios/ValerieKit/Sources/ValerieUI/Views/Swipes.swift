#if canImport(UIKit)
import SwiftUI
import ValerieCore

extension Browser {
    /// Moves the whole app `by` spaces from the one you're in, as a finger does: one space at most, with a soft stop at the ends.
    func pullSpaces(_ by: Double) {
        settleList()
        between = spacePosition(by)
        feelSpaces(by, point: 0.42)
    }

    /// The finger let go `by` spaces away and was heading for `heading`: on to the next one after a clear move or a flick, or back.
    func releaseSpaces(_ by: Double, heading: Double) {
        let goes = abs(by) > 0.42 || (abs(by) > 0.14 && by * heading > 0 && abs(heading) > 0.6)
        let here = state.activeSpace, next = min(max(goes ? here + (by > 0 ? 1 : -1) : here, 0), state.spaces.count - 1)
        feelSpacesEnd(goes: goes, changes: next != here)
        withAnimation(Motion.space) { between = Double(next) } completion: { [self] in
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { finishSwipe(to: next) }
        }
    }

    private func spacePosition(_ by: Double) -> Double {
        let here = Double(state.activeSpace), last = Double(state.spaces.count - 1), held = min(max(here + by, here - 1), here + 1)
        return held < 0 ? held * 0.25 : held > last ? last + (held - last) * 0.25 : held
    }
}

/// What a finger does on the controls, at the bottom or at the side, and on the row of spaces. Along them changes space; away from their edge brings
/// the tabs. The first few points decide which, and from then on the page or the list stays with your finger.
struct BarSwipes: ViewModifier {
    enum Pulls: Equatable { case tabs, sidebar(width: CGFloat), nothing }
    var edge: StageLayout.Edge
    var pulls = Pulls.tabs
    @Environment(Browser.self) private var browser
    @Environment(\.layoutDirection) private var direction
    @State private var axis: Axis?
    @State private var start: CGFloat = 0
    @GestureState private var held = false

    private var upright: Bool { edge != .bottom }

    func body(content: Content) -> some View {
        content
            // First in line, so a swipe that starts and ends on a button doesn't press it too.
            .highPriorityGesture(drag)
            .onChange(of: held) { if !held, axis != nil { cancelled() } }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .updating($held) { _, held, _ in held = true }
            .onChanged { v in
                if axis == nil {
                    // Changing space takes a clear move along the controls; anything slanted is for the tabs.
                    let w = abs(v.translation.width), h = abs(v.translation.height)
                    axis = upright ? (h > w * 1.3 ? .vertical : .horizontal) : w > h * 1.3 ? .horizontal : .vertical
                    start = browser.sidebarPull ?? (browser.sidebarShown ? 1 : 0)
                    browser.feelSoon(.threshold)
                }
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { moved(v.translation) }
            }
            .onEnded { v in
                if alongTheBar {
                    browser.releaseSpaces(spaces(v.translation), heading: spaces(v.predictedEndTranslation))
                } else {
                    switch pulls {
                    case .tabs: browser.releaseDrawer(speed: inwards(v.velocity))
                    case .sidebar(let width):
                        let shown = start + (inwards(v.translation) + inwards(v.velocity) * 0.18) / width > 0.5
                        browser.slideSidebar(to: shown)
                    case .nothing: break
                    }
                }
                axis = nil
            }
    }

    private var alongTheBar: Bool { (axis == .vertical) == upright }

    private func moved(_ s: CGSize) {
        guard !alongTheBar else { return browser.pullSpaces(spaces(s)) }
        let d = inwards(s)
        switch pulls {
        // The list starts behind the controls, so it catches up with the finger first and then stays with it.
        case .tabs: browser.drawerPull = browser.drawerOpen ? browser.drawerExtent + d : max(0, d + min(64, d))
        case .sidebar(let width):
            if edge == .bottom { browser.barPulls = true }
            browser.pullSidebar(min(1, max(0, start + d / width)))
        case .nothing: break
        }
    }

    /// The system took the touch away: everything goes back to where it was.
    private func cancelled() {
        axis = nil
        if browser.between != nil { browser.releaseSpaces(0, heading: 0) }
        if browser.drawerPull != nil { browser.showTabs(browser.drawerOpen) }
        if browser.sidebarPull != nil { browser.slideSidebar(to: browser.sidebarShown) }
    }

    /// The controls are short, so the page moves further than the finger.
    private func spaces(_ s: CGSize) -> Double { -Double(upright ? s.height : direction == .leftToRight ? s.width : -s.width) / 220 }

    private func inwards(_ s: CGSize) -> CGFloat {
        guard upright else { return -s.height }
        return (edge == .trailing) == (direction == .leftToRight) ? -s.width : s.width
    }
}

/// With `mobile.space_swipe: anywhere`, sideways over a start page goes to the next space too. Rows that scroll sideways keep their swipes, and so does a tile
/// you're holding.
struct StartPageSwipes: UIViewRepresentable {
    var browser: Browser
    var area: CGRect

    func makeUIView(context: Context) -> Anchor { Anchor(browser) }
    func updateUIView(_ v: Anchor, context: Context) { v.area = area }
    static func dismantleUIView(_ v: Anchor, coordinator: ()) { v.detach() }

    /// Takes no touches itself: its recognizer sits on the window, over whatever the start page is made of.
    final class Anchor: UIView, UIGestureRecognizerDelegate {
        private let browser: Browser
        private let pan = UIPanGestureRecognizer()
        private var began: TimeInterval = 0
        var area = CGRect.zero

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
            guard browser.config.mobile.spaceSwipe == .anywhere, browser.activeTab == nil, browser.sheet == nil, browser.commandBar == nil, browser.renaming == nil,
                  !browser.drawerOpen, browser.device.welcomed, let window else { return false }
            var p = touch.location(in: window)
            if sign < 0 { p.x = window.bounds.width - p.x }
            guard area.contains(p) else { return false }
            var v = touch.view
            while let here = v {
                if let s = here as? UIScrollView, s.isScrollEnabled, s.contentSize.width > s.bounds.width + 1 { return false }
                v = here.superview
            }
            began = touch.timestamp
            return true
        }

        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g === pan else { return super.gestureRecognizerShouldBegin(g) }
            let v = pan.velocity(in: window)
            return abs(v.x) > abs(v.y) * 1.2 && browser.dragging == nil && ProcessInfo.processInfo.systemUptime - began < 0.35
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { other is UIPanGestureRecognizer }

        @objc private func moved() {
            let width = max(1, area.width), x = -pan.translation(in: window).x * sign / width
            switch pan.state {
            case .began, .changed: browser.pullSpaces(x)
            case .ended: browser.releaseSpaces(x, heading: x - pan.velocity(in: window).x * sign / width * 0.2)
            case .cancelled, .failed: browser.releaseSpaces(0, heading: 0)
            default: break
            }
        }
    }
}
#endif
