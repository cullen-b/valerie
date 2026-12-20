#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// A tap on a control, and how to take back what it did.
struct FirstTap {
    var at: CGPoint
    /// When the finger came down, in the touches' own time: the app may be busy with what the first tap started.
    var when: TimeInterval
    var undo: @MainActor (Browser) -> Void
}

extension Browser {
    /// A control just did what one tap does. A second one right there opens the command bar instead.
    func tapped(undo: @escaping @MainActor (Browser) -> Void) {
        guard config.mobile.doubleTapSearches else { return }
        tapped = FirstTap(at: touch.at, when: touch.when, undo: undo)
    }

    func isSecondTap(_ p: CGPoint, _ when: TimeInterval) -> Bool {
        guard let t = tapped, sheet == nil else { return false }
        return when - t.when < 0.4 && hypot(p.x - t.at.x, p.y - t.at.y) < 24
    }

    /// The second tap hit a key that had just come up.
    func secondKey() -> Bool {
        guard let t = tapped, ProcessInfo.processInfo.systemUptime - t.when < 0.6 else { return false }
        newSearch()
        return true
    }

    /// Two quick taps: the command bar, empty.
    func newSearch() {
        tapped?.undo(self)
        tapped = nil
        feel(.snap)
        commandBar = .newTab
    }
}

/// Takes the second of two quick taps on a control, whatever the first one has put there by now. It lies over the whole window and
/// lets every other touch through.
struct SecondTap: UIViewRepresentable {
    var browser: Browser

    final class Catcher: UIView {
        private let browser: Browser

        init(_ b: Browser) {
            browser = b
            super.init(frame: .zero)
            autoresizingMask = [.flexibleWidth, .flexibleHeight]
            accessibilityElementsHidden = true
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap)))
        }

        required init?(coder: NSCoder) { nil }

        @objc private func tap() { browser.newSearch() }

        override func hitTest(_ p: CGPoint, with event: UIEvent?) -> UIView? {
            guard let event, event.type == .touches else { return nil }
            browser.endLostDrag()
            if browser.isSecondTap(p, event.timestamp) { return self }
            browser.touch = (p, event.timestamp)
            return nil
        }
    }

    final class Probe: UIView {
        var catcher: Catcher?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            catcher?.removeFromSuperview()
            guard let window, let catcher else { return }
            catcher.frame = window.bounds
            window.addSubview(catcher)
        }
    }

    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        v.catcher = Catcher(browser)
        return v
    }
    func updateUIView(_ v: Probe, context: Context) {}
    static func dismantleUIView(_ v: Probe, coordinator: ()) { v.catcher?.removeFromSuperview() }
}
#endif
