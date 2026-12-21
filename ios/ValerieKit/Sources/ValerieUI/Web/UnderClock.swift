#if canImport(UIKit)
import SwiftUI
import WebKit

extension Page {
    /// Whether something you can tap lies mostly under `spot`, a part of the web view. Links in running text and wide things that stick out don't count.
    func hasButton(under spot: CGRect) async -> Bool {
        let script = """
        const v = visualViewport, k = v.width / width, at = (x, y) => [v.offsetLeft + x * k, v.offsetTop + y * k];
        const [left, top] = at(spot[0], spot[1]), [right, bottom] = at(spot[0] + spot[2], spot[1] + spot[3]);
        const controls = 'a[href], button, input:not([type=hidden]), select, textarea, summary, label, [onclick], [role=button], [role=link], [role=tab], [role=menuitem], [role=checkbox], [role=switch], [role=combobox]';
        const page = getComputedStyle(document.body ?? document.documentElement).cursor, seen = new Set();
        const control = node => {
          const found = node.closest(controls);
          if (found) return found;
          let hand = null;
          for (let n = node; n && n !== document.body && page !== 'pointer' && getComputedStyle(n).cursor === 'pointer'; n = n.parentElement) hand = n;
          return hand;
        };
        for (let row = 0; row < 8; row++) for (let column = 0; column < 3; column++) {
          const x = left + (right - left) * (column + 0.5) / 3, y = top + (bottom - top) * (row + 0.5) / 8;
          let node = document.elementFromPoint(x, y);
          while (node?.shadowRoot) {
            const inner = node.shadowRoot.elementFromPoint(x, y);
            if (!inner || inner === node) break;
            node = inner;
          }
          const c = node && (control(node) ?? (node.getRootNode().host ? control(node.getRootNode().host) : null));
          if (!c || seen.has(c)) continue;
          seen.add(c);
          if (c.localName === 'a' && getComputedStyle(c).display === 'inline' && !c.querySelector('img, svg, picture')) continue;
          const r = c.getBoundingClientRect(), w = Math.min(r.right, right) - Math.max(r.left, left), h = Math.min(r.bottom, bottom) - Math.max(r.top, top);
          if (w > 0 && h > 0 && w * h > r.width * r.height * 0.25) return true;
        }
        return false;
        """
        let about: [String: Any] = ["spot": [spot.minX, spot.minY, spot.width, spot.height].map(Double.init), "width": Double(web.bounds.width)]
        return await withCheckedContinuation { c in
            web.__callAsyncJavaScript(script, arguments: about, inFrame: nil, in: .defaultClient) { found, _ in c.resume(returning: found as? Bool ?? false) }
        }
    }
}

/// Where something is while an animation moves it.
nonisolated final class SidebarSpot: @unchecked Sendable { var at: CGFloat = 0 }

/// Moves with the sidebar while it slides: `by` is how far away it is when the sidebar is gone, at most `most`.
struct SidebarSlides: ViewModifier {
    var by: CGFloat
    var most = CGFloat.infinity
    @Environment(Browser.self) private var browser

    func body(content: Content) -> some View { content.modifier(Moved(at: browser.sidebarPull ?? 1, by: by, most: most, spot: browser.sidebarSpot)) }

    private nonisolated struct Moved: ViewModifier, Animatable {
        var at: CGFloat
        var by, most: CGFloat
        let spot: SidebarSpot
        var animatableData: CGFloat {
            get { at }
            set { (at, spot.at) = (newValue, newValue) }
        }
        // Never past its place: it would come loose from the edge of the screen.
        @MainActor func body(content: Content) -> some View { content.offset(x: max(-most, min(most, by * max(0, 1 - at)))) }
    }
}

/// The bar at the bottom while a finger on it brings the sidebar.
struct FadesForSidebar: ViewModifier {
    var fades: Bool
    @Environment(Browser.self) private var browser
    func body(content: Content) -> some View { content.opacity(fades ? 1 - 0.9 * (browser.sidebarPull ?? (browser.sidebarShown ? 1 : 0)) : 1) }
}

/// While the clock floats over a page, looks now and then for a button under it: soon after the page moved or changed, seldom while it rests.
struct ButtonUnderClock: ViewModifier {
    var page: Page?
    /// Where in the window the clock is when it shows. Nil: it's not over the page.
    var spot: CGRect?
    @Binding var found: Bool

    private struct Watch: Equatable {
        var page: ObjectIdentifier?
        var spot: CGRect?
    }

    func body(content: Content) -> some View {
        content.task(id: Watch(page: page.map { ObjectIdentifier($0) }, spot: spot)) {
            guard let page, let spot else { return found = false }
            var pause = 0.0, clear = 0, last: (CGPoint, URL?, Bool)?
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(pause))
                let web = page.web, scroll = web.scrollView, now = (scroll.contentOffset, web.url, page.loading)
                if last.map({ $0 != now }) ?? true { (pause, last) = (0.3, now) } else { pause = min(2, pause * 1.6) }
                guard !Task.isCancelled else { return }
                guard page.painted, page.problem == nil else { found = false; pause = 0.3; continue }
                if scroll.isDragging || scroll.isDecelerating || web.bounds.width < 1 { continue }
                // Of two pages side by side, one starts further on.
                let under = await page.hasButton(under: web.convert(spot, from: nil))
                guard !Task.isCancelled else { return }
                // Back only when it's sure, so the clock never flickers.
                clear = under ? 0 : clear + 1
                if under != found, under || clear > 1 { found = under }
            }
        }
    }
}
#endif
