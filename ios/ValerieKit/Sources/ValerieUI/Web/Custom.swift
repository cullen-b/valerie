#if canImport(UIKit)
import SwiftUI
import ValerieCore
import WebKit

extension Page {
    /// Puts the scripts that you allowed into this page's list, from its next load on.
    func setScripts() {
        guard let browser else { return }
        let own = browser.config.mobile.scripts.filter { browser.asks.allowed.contains($0.asCode.id) }.flatMap(\.sources)
        let hides = SiteRule.script(browser.config.rules)
        // WebKit's list is a live one: whatever stays has to be copied out before it's emptied, or a release build reads past its end and crashes.
        let c = web.configuration.userContentController, all = c.userScripts, others = all.filter { !$0.source.hasPrefix(CustomScript.mark) }
        let ours = browser.pageScript
        guard all.filter({ $0.source.hasPrefix(CustomScript.mark) }).map(\.source) != [ours] + [hides].compactMap(\.self) + own.map(\.code) else { return }
        c.removeAllUserScripts()
        others.forEach(c.addUserScript)
        c.addUserScript(WKUserScript(source: ours, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        if let hides { c.addUserScript(WKUserScript(source: hides, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: WKWebView.own)) }
        for s in own { c.addUserScript(WKUserScript(source: s.code, injectionTime: s.atStart ? .atDocumentStart : .atDocumentEnd, forMainFrameOnly: true, in: WKWebView.own)) }
    }
}

extension UIWindow {
    static let shaken = Notification.Name("valerie.shaken")

    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake { NotificationCenter.default.post(name: Self.shaken, object: self) }
        super.motionEnded(motion, with: event)
    }
}

/// Shaking the phone, and three fingers on the window, for `mobile.gestures`. What isn't set stays the page's.
struct OwnGestures: UIViewRepresentable {
    var browser: Browser

    final class Probe: UIView, UIGestureRecognizerDelegate {
        private let browser: Browser
        private var added: [(PhoneGesture, UIGestureRecognizer)] = []
        private var shakes: (any NSObjectProtocol)?
        private var typing = false

        init(_ b: Browser) {
            browser = b
            super.init(frame: .zero)
            let tap = UITapGestureRecognizer(target: self, action: #selector(did)), up = UISwipeGestureRecognizer(target: self, action: #selector(did)), down = UISwipeGestureRecognizer(target: self, action: #selector(did))
            (tap.numberOfTouchesRequired, up.numberOfTouchesRequired, down.numberOfTouchesRequired, up.direction, down.direction) = (3, 3, 3, .up, .down)
            added = [(.threeFingerTap, tap), (.threeFingerSwipeUp, up), (.threeFingerSwipeDown, down)]
            added.forEach { $1.delegate = self }
            for (name, up) in [(UIResponder.keyboardWillShowNotification, true), (UIResponder.keyboardDidHideNotification, false)] {
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.typing = up } }
            }
        }

        required init?(coder: NSCoder) { nil }

        override func willMove(toWindow new: UIWindow?) {
            super.willMove(toWindow: new)
            added.forEach { g in
                g.1.view?.removeGestureRecognizer(g.1)
                new?.addGestureRecognizer(g.1)
            }
            if let shakes { NotificationCenter.default.removeObserver(shakes) }
            shakes = new.map { w in
                NotificationCenter.default.addObserver(forName: UIWindow.shaken, object: w, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.act(.shake) } }
            }
        }

        private var busy: Bool { browser.sheet != nil || browser.commandBar != nil || !browser.device.welcomed || browser.tour != nil }

        /// A bug can be in a sheet too. While you type, a shake is the system's "Undo Typing".
        private var shakeReports: Bool { browser.shakeReports && !typing && browser.sheet != .report && browser.device.welcomed && browser.tour == nil }

        override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            !busy && added.first { $1 === g }.map { browser.config.mobile.action(for: $0.0) != nil } ?? false
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        @objc private func did(_ g: UIGestureRecognizer) { if let which = added.first(where: { $1 === g }) { act(which.0) } }

        private func act(_ g: PhoneGesture) {
            guard g == .shake && browser.shakeReports ? shakeReports : !busy, let does = browser.config.mobile.action(for: g) else { return }
            browser.feel(.snap)
            browser.run(does)
        }
    }

    func makeUIView(context: Context) -> Probe { Probe(browser) }
    func updateUIView(_ v: Probe, context: Context) {}
}
#endif
