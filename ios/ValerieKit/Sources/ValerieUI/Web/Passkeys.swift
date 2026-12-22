#if canImport(UIKit)
import ValerieCore
import WebKit

extension Browser {
    /// Whether websites may offer passkeys. iOS gives them only to apps with the default browser entitlement.
    var offersPasskeys: Bool { config.offerPasskeys ?? Self.canBeDefault }
}

enum Passkeys {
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
              if (o?.publicKey) return Promise.reject(new DOMException('Passkeys aren’t available in this browser.', 'NotSupportedError'));
              return real.call(this, o);
            } });
          }
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }
}
#endif
