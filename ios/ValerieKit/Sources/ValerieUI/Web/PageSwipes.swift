#if canImport(UIKit)
import ValerieCore
import WebKit

/// The system swipes a page back and forward by itself and says nothing about it. This follows the same finger, only to
/// tick where letting go will turn the page, and to bump when there's no page that way.
final class PageSwipes: NSObject, UIGestureRecognizerDelegate {
    private unowned let page: Page
    private var swipe = Crossing()
    private var goes = false

    init(_ p: Page) {
        page = p
        super.init()
        for edge in [UIRectEdge.left, .right] {
            let g = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(moved))
            g.edges = edge
            g.delegate = self
            g.cancelsTouchesInView = false
            g.delaysTouchesEnded = false
            p.web.addGestureRecognizer(g)
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func moved(_ g: UIScreenEdgePanGestureRecognizer) {
        let web = page.web, width = max(1, web.bounds.width), far = abs(g.translation(in: web).x)
        #if DEBUG
        if g.state != .changed { Log.line("swipe", "page edge \(g.state.rawValue) at \(Int(g.location(in: web).x)), moved \(Int(far)) of \(Int(width)), \(Int(g.velocity(in: web).x)) pt/s, back \(page.canGoBack), loading \(page.loading)") }
        #endif
        let back = (g.edges == .left) == (web.effectiveUserInterfaceLayoutDirection == .leftToRight)
        switch g.state {
        case .began:
            (swipe, goes) = (Crossing(), back ? page.canGoBack : page.canGoForward)
            page.browser?.feelSoon(goes ? .threshold : .edge)
        case .changed:
            // With nowhere to go nothing moves, so the bump comes once it's clear that you meant it.
            let past = goes ? far > width / 2 : far > min(120, width * 0.3)
            if swipe.moved(past: past) { page.browser?.feel(goes ? .threshold : .edge) }
        case .ended where goes: flicked()
        default: break
        }
    }

    /// A flick turns the page without getting halfway. Only the system knows whether it will, so this waits for it.
    private func flicked() {
        let web = page.web, here = web.backForwardList.currentItem
        var swipe = swipe
        guard swipe.ended(acts: true) else { return }
        Task { [weak page] in
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(20))
                if web.backForwardList.currentItem !== here { return page?.browser?.feel(.threshold) ?? () }
            }
        }
    }
}
#endif
