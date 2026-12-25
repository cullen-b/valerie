#if canImport(UIKit)
import SwiftUI
import WebKit

/// A web view that can leave out the room for the clock: when the clock isn't above the page, or floats over it at the side.
final class PageWebView: WKWebView {
    var noClock = false, underClock = false
    weak var swipe: WideSwipe?
    /// You want this site dark, whatever the phone is.
    var dark = false { didSet { if dark != oldValue { matchSystem() } } }
    func matchSystem() { overrideUserInterfaceStyle = dark ? .dark : UIScreen.main.traitCollection.userInterfaceStyle }
    override var safeAreaInsets: UIEdgeInsets {
        var i = super.safeAreaInsets
        if noClock { i.top = 0 }
        if underClock { (i.left, i.right) = (0, 0) }
        return i
    }
}

/// Holds whichever web view is on screen. The view is moved here as it is, never remade.
struct PageHost: UIViewControllerRepresentable {
    var web: WKWebView
    /// What the floating bar covers at the bottom; pages get it as safe area and keep their own buttons clear of it.
    var covered: CGFloat
    /// The clock stands over the sidebar, so the page has nothing at its top to keep clear of.
    var noClock = false
    /// The clock at the side floats over the page, which has the whole width.
    var underClock = false
    /// The width the page ends at: it lays out once at that width, not again at each step of an animation.
    var width: CGFloat = 0
    /// Keeps the width the page has, while a finger moves the divider.
    var holds = false
    /// The sidebar is on its way. When it starts or stops, the page's new width comes in softly.
    var slides = false

    func makeUIViewController(context: Context) -> HostController { HostController() }

    func updateUIViewController(_ host: HostController, context: Context) {
        let bottom = max(0, covered), changed = host.covered != bottom || host.noClock != noClock || host.underClock != underClock || host.width != width || host.holds != holds
        if host.slides != slides { (host.slides, host.softly) = (slides, true) }
        (host.covered, host.noClock, host.underClock, host.width, host.holds) = (bottom, noClock, underClock, width, holds)
        host.show(web)
        if changed { host.view.setNeedsLayout() }
    }

    static func dismantleUIViewController(_ host: HostController, coordinator: ()) { host.release() }
}

final class HostController: UIViewController {
    private weak var web: WKWebView?
    var covered: CGFloat = 0
    var noClock = false, underClock = false
    var width: CGFloat = 0
    var holds = false
    var slides = false, softly = false
    private weak var before: UIView?

    override func loadView() {
        view = UIView()
        view.backgroundColor = .clear
        view.clipsToBounds = true
    }

    func show(_ next: WKWebView) {
        guard next.superview !== view else { return }
        release()
        web = next
        next.frame = view.bounds
        tell(next)
        (next as? PageWebView)?.matchSystem()
        view.addSubview(next)
        view.setNeedsLayout()
    }

    func release() {
        if let web, web.superview === view { web.removeFromSuperview() }
        web = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let web {
            // WebKit takes a few frames to lay a page out at a new width and shows a blank edge meanwhile. So a page that grows gets
            // its new width at once and is cut off until there's room; one that shrinks shows its own background in what's left.
            let w = holds && web.frame.width > 0 ? web.frame.width : width > 0 ? width : view.bounds.width
            if web.frame.size != CGSize(width: w, height: view.bounds.height) { SlideMeter.note("web \(web.frame.width) to \(w)") }
            if softly, w != web.frame.width { fadeOver(web) }
            softly = false
            web.frame = CGRect(x: 0, y: 0, width: w, height: view.bounds.height)
            view.backgroundColor = w < view.bounds.width - 0.5 ? web.underPageBackgroundColor : .clear
        }
        // `covered` already counts the home indicator, so only the rest is added.
        let want = max(0, covered - (view.window == nil ? 0 : view.safeAreaInsets.bottom - additionalSafeAreaInsets.bottom))
        if abs(additionalSafeAreaInsets.bottom - want) > 0.5 { additionalSafeAreaInsets.bottom = want }
        // The page leaves this point out too; it's there because only a real change makes the system ask the page again.
        let top: CGFloat = noClock ? 1 : 0, left: CGFloat = underClock ? 1 : 0
        if let web { tell(web) }
        if additionalSafeAreaInsets.top != top { additionalSafeAreaInsets.top = top }
        if additionalSafeAreaInsets.left != left { additionalSafeAreaInsets.left = left }
        keepClear()
    }

    /// A page breaks its lines anew at another width. What it looked like stays over it until it has, and then fades away.
    private func fadeOver(_ web: WKWebView) {
        before?.removeFromSuperview()
        guard view.window != nil, web.frame.width > 0, let old = web.snapshotView(afterScreenUpdates: false) else { return }
        old.isUserInteractionEnabled = false
        old.frame = web.frame
        view.addSubview(old)
        before = old
        UIView.animate(withDuration: 0.1, delay: 0.04, options: [.curveEaseOut, .allowUserInteraction]) { old.alpha = 0 } completion: { _ in old.removeFromSuperview() }
    }

    private func tell(_ web: WKWebView) {
        guard let web = web as? PageWebView else { return }
        (web.noClock, web.underClock) = (noClock, underClock)
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        view.setNeedsLayout()
        keepClear()
    }

    /// Pages are laid out clear of the clock, of the controls at the side and of the bar, and are told that nothing is left to avoid.
    /// Without this, one that asks for the whole screen (`viewport-fit=cover`, as Google does) leaves that room free a second time.
    private func keepClear() {
        guard #available(iOS 26.0, *), let web else { return }
        var taken = view.safeAreaInsets
        if noClock { taken.top = 0 }
        if underClock { (taken.left, taken.right) = (0, 0) }
        if web.obscuredContentInsets != taken { SlideMeter.note("insets \(taken.right)") }
        if web.obscuredContentInsets != taken { web.obscuredContentInsets = taken }
        // The same for 100vh and 100svh. WebKit throws when these insets leave nothing of the view, so a small one waits for its next layout.
        let size = web.frame.size
        if web.minimumViewportInset != taken, size.width > 2 * (taken.left + taken.right), size.height > 2 * (taken.top + taken.bottom) {
            web.setMinimumViewportInset(taken, maximumViewportInset: taken)
        }
    }
}
#endif
