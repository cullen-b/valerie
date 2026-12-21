#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// A tap on a control or a tab, how to take back what it did, and what a second one right there does then.
struct FirstTap {
    enum Second { case search, close(TabID), menu(TabID, startPage: Bool, wasOpen: Bool), nothing }

    var at: CGPoint
    /// The tab's own place in the window: just beside it is another tab.
    var area: CGRect?
    /// When the finger came down, in the touches' own time: the app may be busy with what the first tap started.
    var when: TimeInterval
    var second = Second.search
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
        return when - t.when < 0.4 && hypot(p.x - t.at.x, p.y - t.at.y) < 24 && t.area?.contains(p) ?? true
    }

    /// The second tap hit a key that had just come up.
    func secondKey() -> Bool {
        guard let t = tapped, case .search = t.second, ProcessInfo.processInfo.systemUptime - t.when < 0.6 else { return false }
        newSearch()
        return true
    }

    /// The second tap came down where the first one did.
    func secondTap(in view: UIView) {
        guard let t = tapped else { return }
        switch t.second {
        case .search: return newSearch()
        case .close(let id):
            t.undo(self)
            withAnimation(Motion.move) { close(id) }
        case .menu(let id, let startPage, let wasOpen):
            t.undo(self)
            // The first tap opened a page that wasn't there.
            if !wasOpen, state.isSaved(id) { close(id, quietly: true) }
            feel(.snap)
            let place = t.area ?? CGRect(x: t.at.x - 22, y: t.at.y - 22, width: 44, height: 44)
            MenuButton.open(startPage ? tileMenu(for: id) : menu(for: id), at: view.convert(place, from: nil), in: view)
        case .nothing: break
        }
        tapped = nil
    }

    /// A tap on a tab in the list or a start page. A second one takes that back and opens the tab's menu. Set to
    /// close, it puts a saved tab's page away instead, but a page that was closed before the first tap stays open.
    func tap(_ id: TabID, in area: CGRect?, startPage: Bool = false) {
        let was = state, list = drawerOpen, closes = canClose(id)
        go(to: id)
        showTabs(false)
        let second: FirstTap.Second
        switch was.isSaved(id) ? config.mobile.doubleTapSavedTab : config.mobile.doubleTapTab {
        case .close: second = closes ? .close(id) : .nothing
        case .menu: second = .menu(id, startPage: startPage, wasOpen: closes)
        case .off: return
        }
        tapped = FirstTap(at: touch.at, area: area, when: touch.when, second: second) {
            $0.edit { s in
                guard s.spaces.map(\.name) == was.spaces.map(\.name) else { return }
                s.activeSpace = was.activeSpace
                for (i, space) in was.spaces.enumerated() where space.active.map({ s.tabs[$0] != nil }) ?? true { s.spaces[i].active = space.active }
            }
            $0.showTabs(list)
        }
    }

    /// Two quick taps: the command bar, empty.
    func newSearch() {
        tapped?.undo(self)
        tapped = nil
        feel(.snap)
        commandBar = .newTab
    }
}

/// Takes the second of two quick taps on a control or a tab, whatever the first one has put there by now. It lies over the whole
/// window and lets every other touch through.
struct SecondTap: UIViewRepresentable {
    var browser: Browser

    final class Catcher: UIView {
        private let browser: Browser
        /// Part of the app's own screen: a menu doesn't open from a view that's only in the window.
        weak var screen: UIView?

        init(_ b: Browser) {
            browser = b
            super.init(frame: .zero)
            autoresizingMask = [.flexibleWidth, .flexibleHeight]
            accessibilityElementsHidden = true
            // A finger that comes back and stays isn't a second tap.
            let tap = UITapGestureRecognizer(target: self, action: #selector(tappedAgain)), stays = UILongPressGestureRecognizer()
            tap.require(toFail: stays)
            [stays, tap].forEach(addGestureRecognizer)
        }

        required init?(coder: NSCoder) { nil }

        @objc private func tappedAgain() { if let screen { browser.secondTap(in: screen) } }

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
            catcher.screen = self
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
