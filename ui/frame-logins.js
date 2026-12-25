// Runs in every frame inside a page, called with (CFG) after login-fields.js: sites such as App Store Connect keep their
// sign-in box in a frame of another site, where content.js never runs. Valerie takes each frame's address from the engine.
if (window.top === window) return;
// A sandboxed frame shows a site's address but isn't that site (often somebody's upload), so it gets no login, and its own
// scripts can't put anything in this name's place.
if (self.origin !== location.origin) { Object.defineProperty(window, "__valerieLogins", { value: null, writable: false, configurable: false }); return; }
if (!/^https?:$/.test(location.protocol)) return;
const handler = (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ipc) || window.ipc; // Chromium has only this one
if (!handler) return;
const send = handler.postMessage.bind(handler), stringify = JSON.stringify, keysOf = Object.keys;
// Flat messages only. Not JSON.stringify of an object: a page's toJSON would see it.
const post = ({ t, ...rest }) => {
  let s = '{"t":"frame_login","kind":' + stringify(t);
  for (const k of keysOf(rest)) s += "," + stringify(k) + ":" + (rest[k] == null ? "null" : stringify(rest[k]));
  try { send(s + "}"); } catch (_) {}
};
let shadow = null;
function ui() {
  if (shadow && shadow.host.isConnected) return shadow;
  const host = document.createElement("valerie-ui"), accent = CFG.accent || "#9d8cff";
  (document.documentElement || document.body).appendChild(host);
  shadow = host.attachShadow({ mode: "closed" });
  const css = `
    :host { all: initial !important; position: fixed !important; inset: 0 !important; pointer-events: none !important; z-index: 2147483647 !important; }
    :host([hidden]) { visibility: hidden !important; }
    * { font: 600 11px/1 -apple-system, system-ui, sans-serif; }
    .menu { position: fixed; min-width: 220px; max-height: calc(100vh - 8px); overflow-y: auto; box-sizing: border-box; padding: 5px; border-radius: 10px;
            background: rgba(24,24,32,.97); pointer-events: auto; box-shadow: 0 10px 28px rgba(0,0,0,.35); }
    .menu div { padding: 8px 10px; border-radius: 7px; color: #fff; font-weight: 500; font-size: 12.5px; cursor: default; }
    .menu div:hover { background: ${accent}; }
    .menu div.more { color: rgba(255,255,255,.8); font-weight: 400; }
    .menu small { display: block; color: rgba(255,255,255,.55); font-weight: 400; margin-top: 2px; }
    ${CFG.ui_css || ""}`;
  // A constructed sheet, because a site's CSP can block a <style>.
  try { const sheet = new CSSStyleSheet(); sheet.replaceSync(css); shadow.adoptedStyleSheets = [sheet]; }
  catch { const st = document.createElement("style"); st.textContent = css; shadow.append(st); }
  return shadow;
}
const tr = (text) => (CFG.strings && CFG.strings[text]) || text;
const logins = loginFields({ post, ui, tr, enter: () => {}, frame: true });
Object.defineProperty(window, "__valerieLogins", {
  value: Object.freeze({ accounts: logins.accounts, codes: logins.codes, fill: logins.fill, fillCode: logins.fillCode, loginSpot: logins.loginSpot, fillHere: logins.fillHere }),
  writable: false, configurable: false,
});
