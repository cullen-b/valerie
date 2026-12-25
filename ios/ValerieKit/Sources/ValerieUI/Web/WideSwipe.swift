#if canImport(UIKit)
import ValerieCore
import WebKit

/// Back and forward with a swipe that begins anywhere on the page (`mobile.page_swipe`). What moves sideways by itself keeps its
/// finger: `LinkTaps`' script says what that is. Its word can come after the swipe began, so nothing shows until then. The edges
/// stay the system's own.
final class WideSwipe: NSObject, UIGestureRecognizerDelegate {
    private unowned let page: Page
    private let pan = UIPanGestureRecognizer()
    private let chip = UIView(frame: CGRect(x: 0, y: 0, width: 46, height: 46)), arrow = UIImageView()
    /// Whether the thing under the finger moves sideways; nil until the page has said so.
    private var taken: Bool?
    /// Where the finger came down. When a swipe is about to begin, the recognizer's own translation can still be 0.
    private var start = CGPoint.zero
    private var back = true
    /// The arrow is up, and letting go can turn the page.
    private var shown = false
    private var swipe = Crossing()

    init(_ p: Page) {
        page = p
        super.init()
        pan.addTarget(self, action: #selector(moved))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        pan.allowedScrollTypesMask = []
        pan.cancelsTouchesInView = false
        pan.delaysTouchesEnded = false
        p.web.addGestureRecognizer(pan)
        chip.layer.cornerRadius = 23
        chip.layer.shadowOpacity = 0.25
        chip.layer.shadowRadius = 8
        chip.layer.shadowOffset = CGSize(width: 0, height: 2)
        chip.isUserInteractionEnabled = false
        chip.isAccessibilityElement = false
        arrow.frame = chip.bounds
        arrow.contentMode = .center
        chip.addSubview(arrow)
    }

    /// The page has said that nothing under the finger moves by itself.
    var isFree: Bool { taken == false }

    /// What the page says about the finger that just came down.
    func touched(moves: Bool) {
        note("the page says it \(moves ? "moves" : "is free")")
        if moves { pageMoves() } else if taken == nil { taken = false }
    }

    /// The page keeps this finger's moves for itself.
    func pageMoves() {
        taken = true
        note("the page keeps it")
        if pan.state == .began || pan.state == .changed { letGo(pan) }
    }

    private func note(_ text: @autoclosure () -> String) {
        #if DEBUG
        Log.line("swipe", "on the page: " + text())
        #endif
    }

    /// Switching it off for a moment is how a recognizer lets go.
    private func letGo(_ g: UIGestureRecognizer) {
        g.isEnabled = false
        g.isEnabled = true
    }

    /// The page scrolls as always until it's clear that this is a swipe.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        taken = nil
        if g.numberOfTouches == 0 { start = touch.location(in: g.view) }
        return true
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        note("begins? taken \(taken.map(String.init) ?? "unknown"), from \(start), at \(pan.location(in: pan.view)), back \(page.canStepBack), scrolls \(page.web.scrollView.contentSize.width) in \(page.web.scrollView.bounds.width)")
        guard let web = pan.view, taken != true, page.picker == nil, let m = page.browser?.config.mobile, m.swipesAnywhere else { return false }
        let at = pan.location(in: web), by = CGPoint(x: at.x - start.x, y: at.y - start.y)
        guard abs(by.x) > abs(by.y) * 2, start.x > 24, start.x < web.bounds.width - 24 else { return false }
        back = (by.x > 0) == (web.effectiveUserInterfaceLayoutDirection == .leftToRight)
        return (back ? page.canStepBack : page.canGoForward) && !scrollsSideways(web.hitTest(start, with: nil), in: web)
    }

    /// The page itself when it's zoomed in or wider than the screen, or a box in it.
    private func scrollsSideways(_ view: UIView?, in web: UIView) -> Bool {
        var v = view
        while let now = v, now !== web {
            if let s = now as? UIScrollView, s.isScrollEnabled, s.contentSize.width > s.bounds.width + 1 { return true }
            v = now.superview
        }
        return false
    }

    /// How far to go before letting go turns the page.
    private func point(_ web: UIView) -> CGFloat { min(110, web.bounds.width * 0.28) }

    @objc private func moved() {
        guard let web = pan.view else { return }
        let left = back == (web.effectiveUserInterfaceLayoutDirection == .leftToRight), x = pan.translation(in: web).x
        let far = max(0, left ? x : -x), past = far > point(web)
        if pan.state != .changed { note("\(pan.state.rawValue), moved \(Int(far)), taken \(taken.map(String.init) ?? "unknown"), shown \(shown)") }
        switch pan.state {
        case .began, .changed:
            if pan.state == .began { shown = false }
            guard taken == false else { return }
            if !shown {
                shown = true
                swipe = Crossing()
                letGo(page.web.scrollView.panGestureRecognizer)
                page.browser?.feelSoon(.threshold)
                show(at: pan.location(in: web).y, in: web)
            }
            if swipe.moved(past: past) { page.browser?.feel(.threshold) }
            place(far, left, web)
        case .ended where shown:
            let speed = pan.velocity(in: web).x * (left ? 1 : -1), acts = past ? speed > -200 : far > 30 && speed > 800
            if swipe.ended(acts: acts) { page.browser?.feel(.threshold) }
            hide(left, web, acts: acts)
            if acts { if back { page.stepBack() } else { page.web.goForward() } }
        default: if shown { hide(left, web, acts: false) }
        }
    }

    // MARK: the arrow

    private func show(at y: CGFloat, in web: UIView) {
        chip.layer.removeAllAnimations()
        let line = back == (web.effectiveUserInterfaceLayoutDirection == .leftToRight)
        arrow.image = UIImage(systemName: line ? "chevron.left" : "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold))
        chip.transform = .identity
        chip.alpha = 1
        chip.center.y = min(max(y, web.safeAreaInsets.top + 40), web.bounds.height - web.safeAreaInsets.bottom - 40)
        web.addSubview(chip)
    }

    private func place(_ far: CGFloat, _ left: Bool, _ web: UIView) {
        let way = min(1, far / point(web)), x = -23 + 53 * way
        chip.center.x = left ? x : web.bounds.width - x
        let accent = UIColor(page.browser?.look.accentText ?? .blue), full = way >= 1
        chip.backgroundColor = full ? accent : .secondarySystemBackground
        arrow.tintColor = full ? (accent.isLight ? .black : .white) : .label
        let size = UIAccessibility.isReduceMotionEnabled ? 1 : full ? 1.1 : 0.85 + 0.15 * way
        chip.transform = CGAffineTransform(scaleX: size, y: size)
    }

    private func hide(_ left: Bool, _ web: UIView, acts: Bool) {
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.chip.alpha = 0
            if !acts { self.chip.center.x = left ? -23 : web.bounds.width + 23 }
        } completion: { done in if done { self.chip.removeFromSuperview() } }
    }
}

private extension UIColor {
    var isLight: Bool {
        var (r, g, b, a) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return 0.299 * r + 0.587 * g + 0.114 * b > 0.6
    }
}
#endif
