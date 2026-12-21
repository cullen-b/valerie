#if canImport(UIKit)
import SwiftUI
import ValerieCore

/// A tap on a control or a tab, how to take back what it did, and what a second one right there does then.
struct FirstTap {
    enum Second { case search, close(TabID), menu(TabID, startPage: Bool), nothing }

    var at: CGPoint
    /// The tab's own place in the window: just beside it is another tab.
    var area: CGRect?
    /// When the finger came down, in the touches' own time: the app may be busy with what the first tap started.
    var when: TimeInterval
    var second = Second.search
    var undo: @MainActor (Browser) -> Void
}

/// A tab you tapped once: its page loads, and nothing moves until it's clear that no second tap comes.
struct TabWait {
    var id: TabID
    var since: TimeInterval
    /// This tap made its page.
    var fresh = false
    var goes: Task<Void, Never>?
}

extension Browser {
    /// A control just did what one tap does. A second one right there opens the command bar instead.
    func tapped(undo: @escaping @MainActor (Browser) -> Void) {
        guard config.mobile.doubleTapSearches else { return }
        tapped = FirstTap(at: touch.at, when: touch.when, undo: undo)
    }

    func isSecondTap(_ p: CGPoint, _ when: TimeInterval) -> Bool {
        guard let t = tapped, sheet == nil else { return false }
        return when - t.when < max(0.4, config.mobile.doubleTapWait) && hypot(p.x - t.at.x, p.y - t.at.y) < 24 && t.area?.contains(p) ?? true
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
        // Once the page has come, a late second tap does nothing: it must not press something in it either.
        switch t.second {
        case .search: return newSearch()
        case .close(let id) where waiting == id:
            endWait()
            withAnimation(Motion.move) { close(id) }
        case .menu(let id, let startPage) where waiting == id:
            endWait()
            feel(.snap)
            let place = t.area ?? CGRect(x: t.at.x - 22, y: t.at.y - 22, width: 44, height: 44)
            MenuButton.open(startPage ? tileMenu(for: id) : menu(for: id), at: view.convert(place, from: nil), in: view)
        default: break
        }
        tapped = nil
    }

    /// A tap on a tab in the list or a start page. Its page starts to load at once, but the screen stays as it is until a second tap would
    /// have come. That one opens the tab's menu, or, set to close, puts a saved tab's page away.
    func tap(_ id: TabID, in area: CGRect?, startPage: Bool = false) {
        if waiting == id { return goNow() }
        endWait()
        let second: FirstTap.Second
        switch state.isSaved(id) ? config.mobile.doubleTapSavedTab : config.mobile.doubleTapTab {
        case .close where canClose(id): second = .close(id)
        case .menu: second = .menu(id, startPage: startPage)
        default:
            // Nothing to wait for. A second tap on a closed tab must not press something in the page that comes.
            if state.isSaved(id), config.mobile.doubleTapSavedTab == .close { tapped = FirstTap(at: touch.at, area: area, when: touch.when, second: .nothing) { _ in } }
            go(to: id)
            return showTabs(false)
        }
        tapped = FirstTap(at: touch.at, area: area, when: touch.when, second: second) { _ in }
        wait = TabWait(id: id, since: touch.when)
        waiting = id
        goSoon(at: touch.when + config.mobile.doubleTapWait, loads: true)
    }

    private func goSoon(at when: TimeInterval, loads: Bool = false) {
        wait?.goes?.cancel()
        wait?.goes = Task { [weak self] in
            if loads {
                // First the row lights up: making a page holds up the screen for a moment.
                try? await Task.sleep(for: .milliseconds(20))
                guard !Task.isCancelled else { return }
                self?.loadWaiting()
            }
            try? await Task.sleep(for: .seconds(max(0, when - ProcessInfo.processInfo.systemUptime)))
            // A touch that came while the app was busy is only heard now.
            if ProcessInfo.processInfo.systemUptime > when + 0.02 { try? await Task.sleep(for: .milliseconds(30)) }
            if !Task.isCancelled { self?.goNow() }
        }
    }

    /// No second tap came.
    func goNow() {
        guard let w = wait else { return }
        w.goes?.cancel()
        (wait, waiting) = (nil, nil)
        guard state.tabs[w.id] != nil else { return }
        go(to: w.id)
        showTabs(false)
        if w.fresh { settle(w.id) }
    }

    /// Something else happened first: you stay where you are, and a page that only this tap loaded goes away again.
    func endWait() {
        guard let w = wait else { return }
        w.goes?.cancel()
        // The page goes first, so that nothing it still says is heard.
        if w.fresh { drop(w.id) }
        (wait, waiting) = (nil, nil)
    }

    /// Another touch than the second tap calls the first one off. The second tap itself holds it up: it counts when the finger lifts, and
    /// if it turns into something else, the page comes after all.
    func touched(second: Bool, _ when: TimeInterval) {
        guard let w = wait, when > w.since else { return }
        if second { goSoon(at: when + 0.6) } else { endWait() }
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
            let second = browser.isSecondTap(p, event.timestamp)
            browser.touched(second: second, event.timestamp)
            if second { return self }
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
