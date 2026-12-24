// Runs in every frame before the page. Valerie can't do passkeys until Apple grants it the browser passkey permission,
// and WebKit still offers them, so sites show a passkey prompt that never finishes. Hiding them makes sites offer
// passwords or "try another way" instead.
(() => {
  // Frames have no window.ipc, so this goes straight to WebKit's handler (kept now, before the page can replace it).
  const handler = (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ipc) || window.ipc; // Chromium has only the last
  const send = handler && handler.postMessage.bind(handler);
  const wanted = () => {
    const clicked = !!(navigator.userActivation && navigator.userActivation.isActive);
    // A frame (an ad, say) only gets to ask right after a click in it.
    if (send && (clicked || window.top === window)) try { send('{"t":"passkey_wanted","clicked":' + clicked + "}"); } catch (e) {}
  };
  try { delete window.PublicKeyCredential; } catch (e) {}
  // On the prototype: on a tab's first page navigator.credentials may not exist yet when this runs.
  const proto = window.CredentialsContainer && CredentialsContainer.prototype;
  if (!proto) return;
  for (const k of ["create", "get"]) {
    const real = proto[k];
    if (typeof real !== "function") continue;
    Object.defineProperty(proto, k, { configurable: true, writable: true, value(o) {
      if (o && o.publicKey && !(k === "get" && o.mediation === "conditional")) wanted();
      if (o && o.publicKey) return Promise.reject(new DOMException("Passkeys aren't available in this browser.", "NotSupportedError"));
      return real.call(this, o);
    } });
  }
})();
