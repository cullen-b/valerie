#if canImport(UIKit)
import SwiftUI
import WebKit

/// Holds whichever web view is on screen. The view is moved here as it is, never remade.
struct PageHost: UIViewControllerRepresentable {
    var web: WKWebView
    /// What the floating bar covers at the bottom; pages get it as safe area and keep their own buttons clear of it.
    var covered: CGFloat

    func makeUIViewController(context: Context) -> HostController { HostController() }

    func updateUIViewController(_ host: HostController, context: Context) {
        host.show(web)
        let bottom = max(0, covered)
        if host.covered != bottom {
            host.covered = bottom
            host.view.setNeedsLayout()
        }
    }

    static func dismantleUIViewController(_ host: HostController, coordinator: ()) { host.release() }
}

final class HostController: UIViewController {
    private weak var web: WKWebView?
    var covered: CGFloat = 0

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
        next.overrideUserInterfaceStyle = UIScreen.main.traitCollection.userInterfaceStyle
        view.addSubview(next)
        view.setNeedsLayout()
    }

    func release() {
        if let web, web.superview === view { web.removeFromSuperview() }
        web = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        web?.frame = view.bounds
        // `covered` already counts the home indicator, so only the rest is added.
        let want = max(0, covered - (view.window == nil ? 0 : view.safeAreaInsets.bottom - additionalSafeAreaInsets.bottom))
        if abs(additionalSafeAreaInsets.bottom - want) > 0.5 { additionalSafeAreaInsets.bottom = want }
        keepClear()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        keepClear()
    }

    /// Pages are laid out clear of the clock and of the controls at the side, and are told that nothing is left to avoid there.
    /// Without this, one that asks for the whole screen (`viewport-fit=cover`, as Google does) leaves that room free a second time.
    private func keepClear() {
        guard #available(iOS 26.0, *), let web else { return }
        var taken = view.safeAreaInsets
        // The bottom isn't counted twice, and with it WebKit puts a field there behind the keyboard's own toolbar.
        taken.bottom = 0
        if web.obscuredContentInsets != taken { web.obscuredContentInsets = taken }
    }
}
#endif
