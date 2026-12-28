#if canImport(UIKit)
import UIKit
import ValerieCore
import WebKit

extension Browser {
    /// Whether websites may offer passkeys. iOS gives them only to apps with the default browser entitlement.
    var offersPasskeys: Bool { config.offerPasskeys ?? Self.canBeDefault }

    /// A page asked for a passkey, which it can't have yet. Otherwise you'd only see whatever error the site makes of that.
    fileprivate func refusedPasskey(_ page: Page) {
        guard page.id == activeTab, let url = page.web.url else { return }
        Log.line("passkeys", "a page asked for a passkey, which this build can't give")
        say("Passkeys don’t work in Valerie on this \(UIDevice.current.localizedModel) yet", action: ("Open in Safari", { Self.openInSafari(url) }), stays: 10)
    }

    /// In Safari itself: a plain address could go to the site's own app or to another default browser.
    private static func openInSafari(_ url: URL) {
        guard url.scheme?.hasPrefix("http") == true, let safari = URL(string: "x-safari-" + url.absoluteString) else { return }
        UIApplication.shared.open(safari) { ok in
            guard !ok else { return }
            Log.line("passkeys", "Safari didn't take the address, so the system picks an app")
            UIApplication.shared.open(url)
        }
    }
}

enum Passkeys {
    /// What the page's side calls out to ours. Not a message handler there: sites would see `window.webkit`, which Safari doesn't have.
    private static let refused = "valerie-passkey-refused"

    /// Runs in every frame before the page, like the desktop's ui/hide-passkeys.js: sites then offer another way to sign in.
    static var hidden: WKUserScript {
        WKUserScript(source: """
        (() => {
          try { delete window.PublicKeyCredential; } catch {}
          const proto = window.CredentialsContainer?.prototype;
          if (!proto) return;
          for (const k of ['create', 'get']) {
            const real = proto[k];
            if (typeof real !== 'function') continue;
            Object.defineProperty(proto, k, { configurable: true, writable: true, value(o) {
              if (o?.publicKey) {
                // `conditional` only waits in a field's suggestions, so nobody asked for anything yet.
                if (o.mediation !== 'conditional') document.dispatchEvent(new Event('\(refused)'));
                return Promise.reject(new DOMException('Passkeys aren’t available in this browser.', 'NotSupportedError'));
              }
              return real.call(this, o);
            } });
          }
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    /// Says so on the page's tab (`passwords.passkey_note`).
    static func watch(_ page: Page) {
        guard let browser = page.browser, browser.config.passkeyNote, !browser.offersPasskeys, !Browser.canBeDefault else { return }
        let c = page.web.configuration.userContentController
        c.addUserScript(WKUserScript(source: """
        (() => {
          // Once by itself, as after a password, and then only after a tap. A frame, which may be an ad, always needs one.
          let told = self !== top;
          document.addEventListener('\(refused)', () => {
            if (told && !navigator.userActivation?.isActive) return;
            told = true;
            webkit.messageHandlers.\(Listener.name).postMessage(null);
          });
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Listener.world))
        c.add(Listener(), contentWorld: Listener.world, name: Listener.name)
    }

    private final class Listener: NSObject, WKScriptMessageHandler {
        static let name = "valeriePasskeys", world = WKContentWorld.world(name: "valerie-passkeys")

        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let page = message.webView?.navigationDelegate as? Page else { return }
            page.browser?.refusedPasskey(page)
        }
    }
}
#endif
