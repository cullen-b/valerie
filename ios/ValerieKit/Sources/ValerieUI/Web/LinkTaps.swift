#if canImport(UIKit)
import SwiftUI
import UIKit.UIGestureRecognizerSubclass
import ValerieCore
import WebKit

/// Two quick taps on a link, or one with two fingers, open it in a tab behind the page you're on. Two quick taps where there's
/// nothing to press open the command bar.
///
/// No tap waits for this. The first of two goes to the page at once, as any tap does, and when the second one comes, what the
/// first did is taken back. The page's script only says what a finger was on.
final class LinkTaps: NSObject, WKScriptMessageHandler {
    /// The last single tap, which may turn out to be the first of two.
    private struct Tap {
        weak var page: Page?
        var at: CGPoint
        var up: TimeInterval?
        /// Where the page was in its history when the finger came down.
        var before: WKBackForwardListItem?
        /// The link right under the finger, and the one that the page's click went to: a tap may miss by a little.
        var touched: URL?, clicked: URL?
        var known = false
        /// Nothing under the finger takes taps, as far as the page's script can see.
        var empty = false
        /// The page did something with the tap after all.
        var acted = false
        /// It started a navigation, or opened a tab by itself.
        var went = false
        var opened: TabID?
        /// The second tap came before a busy page could say what the first one was on.
        var twice = false
        var link: URL? { clicked ?? touched }
        var didNothing: Bool { known && empty && !acted && !went && opened == nil && link == nil }
    }

    /// A link that was opened behind its page. What the page still does because of the tap doesn't count any more.
    private struct Taken {
        weak var page: Page?
        var link: URL
        var before: WKBackForwardListItem?
        let began = ContinuousClock.now
        var undone = 0
        var fresh: Bool { ContinuousClock.now - began < .seconds(3) }
    }

    private var first: Tap?
    /// The second tap's finger, whose own place counts as well: a button may be right next to nothing.
    private var second: (known: Bool, empty: Bool, up: Bool, fingers: LinkTapRecognizer)?
    private var taken: Taken?
    private var both: (page: ObjectIdentifier, link: URL?)?
    private var waiting: Page?

    // MARK: the page's script

    private static let name = "valerieLinkTaps"
    private static let script = """
    (() => {
      const say = (kind, link, empty, sideways) => webkit.messageHandlers.valerieLinkTaps.postMessage({ kind, link, empty, sideways });
      const linkAt = node => {
        for (; node; node = node.parentNode || node.host) {
          if (node.nodeType !== 1) continue;
          if (node.isContentEditable || ['input', 'textarea', 'select', 'button'].includes(node.localName)) return null;
          if (node.localName !== 'a' && node.localName !== 'area') continue;
          const raw = node.getAttribute('href') ?? node.getAttributeNS('http://www.w3.org/1999/xlink', 'href');
          if (raw === null) continue;
          if (node.hasAttribute('download')) return null;
          let to;
          try { to = new URL(raw, document.baseURI); } catch { return null; }
          if (!/^https?:$/.test(to.protocol)) return null;
          const samePage = to.href.includes('#') && to.href.split('#')[0] === location.href.split('#')[0];
          return samePage ? null : to.href;
        }
        return null;
      };
      const under = e => linkAt(e.composedPath()[0]);

      const presses = new Set(['a', 'area', 'button', 'input', 'select', 'option', 'textarea', 'label', 'summary', 'map', 'object', 'embed']);
      const shows = new Set(['video', 'audio', 'canvas', 'object', 'embed', 'iframe', 'model-viewer']);
      const roles = /^(button|link|checkbox|radio|switch|tab|menuitem[a-z]*|option|slider|spinbutton|textbox|searchbox|combobox|listbox|treeitem|scrollbar|application)$/;
      const handlers = ['onclick', 'ondblclick', 'onmousedown', 'onmouseup', 'onpointerdown', 'onpointerup', 'ontouchstart', 'ontouchend'];
      // It moves or zooms by itself under a finger: a carousel, a map, a game.
      const moves = t => t === 'none' || t === 'pinch-zoom' || /pan-(x|left|right)/.test(t) !== /pan-(y|up|down)/.test(t);
      // Whether a tap here presses nothing. Anything in doubt counts as something.
      const isEmpty = (node, x, y) => {
        if (getSelection()?.isCollapsed === false) return false;
        // Some sites put a hand over the whole page, which says nothing about one place.
        const cursor = getComputedStyle(node).cursor;
        if (!/^(auto|default|text|vertical-text)$/.test(cursor) && cursor !== getComputedStyle(document.body ?? node).cursor) return false;
        // A player's own controls often lie over the video instead of in it.
        if (document.elementsFromPoint(x, y).some(n => shows.has(n.localName))) return false;
        for (let n = node; n; n = n.parentNode || n.host) {
          if (n.nodeType !== 1) continue;
          if (n.isContentEditable || presses.has(n.localName) || shows.has(n.localName) || roles.test(n.getAttribute('role') || '')) return false;
          // What a site sets on its whole page says nothing about this place, except that it takes every touch itself.
          const whole = n === document.body || n === document.documentElement, touch = getComputedStyle(n).touchAction;
          if (touch === 'none' || !whole && (moves(touch) || handlers.some(h => n.hasAttribute(h)))) return false;
        }
        return true;
      };
      // Whether a finger that goes sideways here is the page's: for a carousel, a map, a slider, a wide table, marked text.
      const goesSideways = node => {
        if (getSelection()?.isCollapsed === false) return true;
        for (let n = node; n; n = n.parentNode || n.host) {
          if (n.nodeType !== 1) continue;
          const own = n.getAttribute('role');
          if (['canvas', 'model-viewer', 'object', 'embed'].includes(n.localName) || n.localName === 'input' && n.type === 'range' || n.draggable && n.hasAttribute('draggable')) return true;
          if (own === 'slider' || own === 'scrollbar' || own === 'application' || n.hasAttribute('ontouchmove') || (n === document.activeElement && (n.isContentEditable || /^(input|textarea)$/.test(n.localName)))) return true;
          const s = getComputedStyle(n), t = s.touchAction, whole = n === document.body || n === document.documentElement;
          if (t === 'none' || !whole && t !== 'auto' && t !== 'manipulation' && !/pan-x/.test(t)) return true;
          if (!whole && /auto|scroll/.test(s.overflowX) && n.scrollWidth > n.clientWidth + 1) return true;
        }
        return false;
      };
      let kept = false;
      addEventListener('touchmove', e => {
        if (kept || !e.isTrusted) return;
        setTimeout(() => { if (e.defaultPrevented && !kept) { kept = true; say('moves'); } }, 0);
      }, { capture: true, passive: true });
      // Scripts' own listeners don't show from here, but what they do does: they keep the event, or they change the page.
      const passed = new WeakSet();
      let changes;
      const acted = e => setTimeout(() => { if (e.defaultPrevented || !passed.has(e)) say('acted'); }, 0);
      for (const kind of ['touchstart', 'touchend', 'click']) addEventListener(kind, e => { passed.add(e); }, { passive: true });
      addEventListener('touchend', e => { if (e.isTrusted) acted(e); }, { capture: true, passive: true });
      addEventListener('mousedown', e => {
        if (!e.isTrusted) return;
        changes?.disconnect();
        changes = new MutationObserver(() => say('acted'));
        changes.observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
      }, { capture: true, passive: true });
      addEventListener('touchstart', e => {
        if (!e.isTrusted || e.touches.length > 2) return;
        kept = false;
        if (e.touches.length === 1) {
          const { clientX, clientY } = e.touches[0];
          say('touch', under(e), isEmpty(e.composedPath()[0], clientX, clientY), goesSideways(e.composedPath()[0]));
          return acted(e);
        }
        const [a, b] = e.touches, x = (a.clientX + b.clientX) / 2, y = (a.clientY + b.clientY) / 2;
        say('both', linkAt(document.elementFromPoint(x, y)) ?? linkAt(a.target) ?? linkAt(b.target), false, goesSideways(a.target) || goesSideways(b.target));
      }, { capture: true, passive: true });
      addEventListener('click', e => {
        if (!e.isTrusted) return;
        say('click', under(e));
        acted(e);
        const watching = changes;
        setTimeout(() => watching?.disconnect(), 0);
      }, { capture: true, passive: true });
    })();
    """

    /// With all of it off, pages get neither the script nor the recognizer.
    func watch(_ page: Page) {
        guard let m = page.browser?.config.mobile else { return }
        let taps = m.doubleTapLink != .off || m.twoFingerTapLink != .off || m.doubleTapPage == .commandBar
        guard taps || m.swipesAnywhere || m.tabGrid else { return }
        let c = page.web.configuration.userContentController
        if !c.userScripts.contains(where: { $0.source == Self.script }) {
            c.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
            c.add(self, contentWorld: .defaultClient, name: Self.name)
        }
        if taps { page.web.addGestureRecognizer(LinkTapRecognizer(self, page)) }
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let kind = body["kind"] as? String, let web = message.webView else { return }
        let link = (body["link"] as? String).flatMap { URL(string: $0) }, swipe = (web as? PageWebView)?.swipe
        if kind == "touch" || kind == "both" { swipe?.touched(moves: body["sideways"] as? Bool ?? true) }
        if kind == "moves" { swipe?.pageMoves() }
        switch kind {
        case "touch" where first?.page?.web === web && first?.known == false:
            first?.touched = link
            first?.known = true
            first?.empty = body["empty"] as? Bool ?? false
            if first?.twice == true { tappedTwice() }
        case "touch" where second?.known == false:
            second?.known = true
            second?.empty = body["empty"] as? Bool ?? false
            guard opensBar else { break }
            if second?.up == true { openBar() } else { second?.fingers.take() }
        case "acted" where first?.page?.web === web && second?.known != true: first?.acted = true
        case "click" where first?.page?.web === web && first?.clicked == nil: first?.clicked = link
        case "both":
            both = (ObjectIdentifier(web), link)
            if let page = waiting, page.web === web { tappedWithTwo(page) }
        default: break
        }
    }

    // MARK: fingers

    fileprivate func begin(_ page: Page, at: CGPoint) {
        first = Tap(page: page, at: at, before: page.web.backForwardList.currentItem)
        (both, waiting, second) = (nil, nil, nil)
    }

    /// The one finger is up again. Whatever link it was on is meant this time, so nothing is held back any more.
    fileprivate func tapped(at time: TimeInterval) {
        first?.up = time
        taken = nil
    }

    fileprivate func forget() { (first, second) = (nil, nil) }

    /// Whether a finger that comes down now makes it two taps, in the page or in the tab that the first one opened.
    fileprivate func isSecond(_ page: Page, at: CGPoint, time: TimeInterval, _ fingers: LinkTapRecognizer) -> Bool {
        guard let f = first, let up = f.up, time - up < 0.3, hypot(at.x - f.at.x, at.y - f.at.y) < 40 else { return false }
        guard f.page === page || f.opened == page.id, let m = page.browser?.config.mobile else { return false }
        guard f.link != nil ? m.doubleTapLink != .off : m.doubleTapPage == .commandBar && f.didNothing || !f.known else { return false }
        second = (false, false, false, fingers)
        return true
    }

    fileprivate var onLink: Bool { first?.link != nil && first?.page?.browser?.config.mobile.doubleTapLink != .off }

    /// Both taps were on nothing, as far as the page has said by now.
    private var opensBar: Bool { first?.didNothing == true && second?.empty == true && first?.page?.browser?.config.mobile.doubleTapPage == .commandBar }

    private func openBar() {
        guard let browser = first?.page?.browser else { return }
        forget()
        browser.feel(.snap)
        browser.commandBar = .newTab
    }

    fileprivate func tappedTwice() {
        if first?.known == false {
            first?.twice = true
            return
        }
        if first?.link == nil {
            second?.up = true
            return opensBar ? openBar() : ()
        }
        defer { forget() }
        guard let f = first, let link = f.link, let page = f.page, let browser = page.browser else { return }
        let how = browser.config.mobile.doubleTapLink
        guard how != .off else { return }
        taken = Taken(page: page, link: link, before: f.before)
        // The first tap opened a tab by itself (target=_blank), so that's the one.
        if let tab = f.opened, browser.state.tabs[tab] != nil {
            guard how == .backgroundTab else { return browser.feel(.snap) }
            browser.go(to: page.id)
            return opened(behind: page)
        }
        if page.web.backForwardList.currentItem !== f.before { takeBack(page, to: f.before) } else if f.went { page.web.stopLoading() }
        open(link, from: page, how)
    }

    fileprivate func tappedWithTwo(_ page: Page) {
        guard let how = page.browser?.config.mobile.twoFingerTapLink, how != .off else { return }
        // A busy page may not have said yet what's under the fingers.
        guard let b = both, b.page == ObjectIdentifier(page.web) else { return waiting = page }
        (both, waiting) = (nil, nil)
        guard let link = b.link else { return }
        // WebKit also makes a click of it, as with the Command key.
        taken = Taken(page: page, link: link, before: page.web.backForwardList.currentItem)
        open(link, from: page, how)
    }

    private func open(_ link: URL, from page: Page, _ how: MobileConfig.LinkTap) {
        guard let browser = page.browser else { return }
        let space = browser.state.place(of: page.id)?.space ?? browser.state.activeSpace
        if how == .newTab { return _ = browser.open(link.absoluteString, in: space, after: page.id) }
        withAnimation(Motion.move) {
            browser.edit { _ = $0.open(link.absoluteString, in: space, after: page.id, onTop: browser.config.newTabsOnTop, activate: false) }
        }
        opened(behind: page)
    }

    /// The tab count says it, so it has to be in view.
    private func opened(behind page: Page) {
        page.barHidden = false
        page.browser?.tabsOpenedBehind += 1
        page.browser?.feel(.snap)
    }

    private func takeBack(_ page: Page, to item: WKBackForwardListItem?) {
        if let item { page.web.go(to: item) }
    }

    // MARK: what the page does because of a tap

    /// Whether a page may go where it wants to. Not to a link that has just been opened behind it.
    func allows(_ page: Page, _ action: WKNavigationAction) -> Bool {
        if action.navigationType != .backForward, holds(page, action) { return false }
        // Not a frame that loads by itself just then, such as an ad.
        if first?.page === page, action.navigationType == .linkActivated || action.targetFrame?.isMainFrame != false { first?.went = true }
        return true
    }

    func allowsWindow(_ page: Page, _ action: WKNavigationAction) -> Bool { !holds(page, action) }

    /// While it's there, the pages' own recognizers leave the taps to it: theirs end when a page leaves the screen.
    fileprivate weak var watcher: LinkTapRecognizer?

    func openedWindow(_ page: Page) {
        guard first?.page === page, let browser = page.browser else { return }
        first?.opened = browser.activeTab
        // The new tab isn't on the screen yet when a second tap comes, so for a moment the window watches for it.
        guard browser.config.mobile.doubleTapLink != .off, let window = page.web.window else { return }
        let fingers = LinkTapRecognizer(self, page)
        window.addGestureRecognizer(fingers)
        watcher = fingers
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            window.removeGestureRecognizer(fingers)
            if watcher === fingers { watcher = nil }
        }
    }

    /// A page that changes its address by itself may only get to it after the second tap.
    func moved(_ page: Page) {
        guard let t = taken, t.page === page, t.fresh, t.undone < 2, page.web.backForwardList.currentItem !== t.before, same(page.web.url, t.link, page) else { return }
        taken?.undone += 1
        takeBack(page, to: t.before)
    }

    private func holds(_ page: Page, _ action: WKNavigationAction) -> Bool {
        guard let t = taken, t.page === page, t.fresh else { return false }
        return action.navigationType == .linkActivated || same(action.request.url, t.link, page)
    }

    private func same(_ a: URL?, _ b: URL, _ page: Page) -> Bool {
        guard let a, a != b else { return a != nil }
        let params = page.browser?.config.trackingParams ?? []
        return Routing.stripTracking(a.absoluteString, params: params) == Routing.stripTracking(b.absoluteString, params: params)
    }
}

/// Watches fingers on a page without holding any of them up. It only ever stops one thing: the page's own answer to the
/// second of two taps on a link or on nothing, which would be a click, a zoom or a selected word.
private final class LinkTapRecognizer: UIGestureRecognizer {
    private let taps: LinkTaps
    private weak var page: Page?
    private var down: [UITouch: CGPoint] = [:]
    private var began: TimeInterval = 0
    private var fingers = 0
    private var second = false

    init(_ t: LinkTaps, _ p: Page) {
        (taps, page) = (t, p)
        super.init(target: nil, action: nil)
        (cancelsTouchesInView, delaysTouchesBegan, delaysTouchesEnded) = (false, false, false)
    }

    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { second && other is UITapGestureRecognizer }

    override func reset() { (down, fingers, second) = ([:], 0, false) }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let page, let t = touches.first, taps.watcher == nil || taps.watcher === self else { return state = .failed }
        let starts = down.isEmpty
        for t in touches { down[t] = t.location(in: nil) }
        fingers = max(fingers, down.count)
        if starts {
            began = t.timestamp
            second = fingers == 1 && taps.isSecond(page, at: t.location(in: nil), time: t.timestamp, self)
            if !second { taps.begin(page, at: t.location(in: nil)) }
        }
        // A finger that only stops the page from scrolling taps nothing.
        if fingers > 2 || second && fingers > 1 || page.web.scrollView.isDecelerating { return stop() }
        if second, taps.onLink, state == .possible { state = .began }
    }

    /// The page has said that both taps are on nothing, so this one isn't for WebKit, which would zoom.
    func take() { if second, !down.isEmpty, state == .possible { state = .began } }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        for t in touches {
            guard let from = down[t] else { continue }
            let to = t.location(in: nil)
            if hypot(to.x - from.x, to.y - from.y) > 12 { return stop() }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        for t in touches { down[t] = nil }
        guard down.isEmpty, let page, let t = touches.first else { return }
        guard t.timestamp - began < 0.35 else { return stop() }
        if second {
            let takes = taps.onLink || state != .possible
            taps.tappedTwice()
            return state = takes ? .ended : .failed
        }
        if fingers == 2 {
            taps.forget()
            taps.tappedWithTwo(page)
        } else {
            taps.tapped(at: t.timestamp)
        }
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { stop() }

    private func stop() {
        taps.forget()
        state = state == .possible ? .failed : .cancelled
    }
}
#endif
