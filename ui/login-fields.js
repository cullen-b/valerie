// Sign-in boxes: offers saved logins and one-time codes in them, fills them, and notices a login being sent so it can be
// saved. One copy for the page itself (content.js) and one for each frame inside it (frame-logins.js), which gives it:
//   post(message)  to Valerie       ui()  the shadow root that lists are drawn in       tr(text), enter(...)  as in content.js
//   frame          true inside a frame: nothing is watched and nothing is filled until you click a sign-in box there
function loginFields({ post, ui, tr, enter, frame }) {
// A sandboxed page shows a site's address but isn't that site: nothing is offered, filled or saved there.
const sandboxed = self.origin !== location.origin;
if (sandboxed) post = () => {};
const valueSetter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set;
const deepActive = () => { let a = document.activeElement; while (a && a.shadowRoot && a.shadowRoot.activeElement) a = a.shadowRoot.activeElement; return a; };
let accounts = [], fillNonce = null, lastField = null, reportedForm = false, menu = null;
// The login picked here before (passwords.remember_choice): Valerie fills it by itself, once per field kind per page.
let autoIndex = -1, autoUser = false, autoPw = false, autoFilling = false, remembers = false;
const visible = (e) => e && e.getClientRects().length > 0;
// Sign-ins built from web components (Reddit) keep their inputs in shadow roots; look there once one gets focus.
let shadowLogin = false;
function allInputs() {
  if (!shadowLogin) return [...document.querySelectorAll("input")];
  const out = [];
  const walk = (root) => { for (const el of root.querySelectorAll("*")) { if (el instanceof HTMLInputElement) out.push(el); if (el.shadowRoot) walk(el.shadowRoot); } };
  walk(document);
  return out;
}
// Some sites put a see-through decoy before the real box (163.com): the ones that show come first.
const shows = (e) => { const r = e.getBoundingClientRect(), s = getComputedStyle(e); return r.width > 4 && r.height > 4 && s.visibility === "visible" && +s.opacity > 0; };
const pwFields = () => {
  const all = (shadowLogin ? allInputs().filter((i) => i.type === "password") : [...document.querySelectorAll("input[type=password]")]).filter(visible);
  return all.length < 2 ? all : [...all.filter(shows), ...all.filter((e) => !shows(e))];
};
function userFieldFor(pw) {
  if (!pw) return null;
  const list = pw.form ? [...pw.form.querySelectorAll("input")] : allInputs();
  let best = null;
  for (const i of list) {
    if (i === pw) break;
    if (/^(text|email|tel|)$/i.test(i.type) && visible(i)) best = i;
  }
  return best || allInputs().find((i) => i.autocomplete === "username" || i.type === "email") || null;
}
const deepTarget = (e) => (e.composedPath ? e.composedPath()[0] : e.target);
function checkLogin() {
  if (reportedForm || document.hidden) return;
  if (pwFields().length || document.querySelector("input[autocomplete~=username], input[type=email]")) { reportedForm = true; loginWatch.disconnect(); post({ t: "login_form" }); }
}
let menuFor = null;
// A login box that the page-wide check hasn't seen, or any in a frame: ask for its accounts.
function askFor(f) {
  if (reportedForm || !(strongLogin(f) || (frame && loginField(f)))) return;
  reportedForm = true; loginWatch.disconnect(); post({ t: "login_form" });
}
function hideMenu() { if (menu) { menu.remove(); menu = null; } menuFor = null; }
// Strong signs on their own; a plain text box counts when it sits before a password or is named like a login.
const strongLogin = (f) => f.type === "password" || f.type === "email" || /username|email/.test(f.autocomplete);
const loginField = (f) => {
  if (!(f instanceof HTMLInputElement)) return false;
  if (strongLogin(f)) return true;
  if (/^(text|tel|)$/i.test(f.type) && /user|email|login|account|identifier/i.test(f.name + " " + f.id)) return true;
  const pw = pwFields()[0];
  return !!(pw && f === userFieldFor(pw));
};
function showAccounts(field) {
  if (!accounts.length) return hideMenu();
  const row = (a, i) => ({ text: a.shown || a.username || "(no username)", sub: "Valerie · " + a.vault + (i === autoIndex ? " · " + tr("fills by itself") : ""),
    msg: { t: "fill", index: i, nonce: fillNonce }, after: () => { if (remembers) autoIndex = i; } });
  // Other spaces' logins wait behind one row; a remembered one from there sits with this space's own.
  const rows = [], others = [];
  accounts.forEach((a, i) => (a.other && i !== autoIndex ? others : rows).push(row(a, i)));
  if (others.length) rows.push({ text: tr("Other spaces") + " (" + others.length + ")", sub: [...new Set(others.map((r) => accounts[r.msg.index].vault))].join(" · ") + " ▾", more: others, cls: "more" });
  if (autoIndex >= 0) rows.push({ text: tr("Don't fill automatically"), sub: tr("Forget the login picked on this site"), cls: "more",
    msg: { t: "forget_password_choice", nonce: fillNonce }, after: () => { autoIndex = -1; } });
  showMenu(field, rows);
}
// Fill the remembered login: the username straight away, the password once a password box shows up (two-page sign-ins).
function autoFill() {
  const a = accounts[autoIndex];
  if (!a || document.hidden) return;
  const pw = pwFields()[0];
  if (pw) {
    const uf = userFieldFor(pw);
    // Someone typed another username: their login, not the remembered one.
    if (autoPw || pw.value || (uf && uf.value && uf.value !== a.username)) return;
    autoPw = true; lastField = pw;
    return post({ t: "fill", index: autoIndex, nonce: fillNonce, auto: true });
  }
  const u = allInputs().find((i) => i.type !== "password" && visible(i) && loginField(i));
  if (autoUser || !u || u.value || !a.username) return;
  autoUser = true; autoFilling = true;
  try { setVal(u, a.username); } finally { autoFilling = false; }
}
// A list under the field; picking a row (a real click) sends its message to Valerie.
function showMenu(field, rows) {
  hideMenu();
  menu = document.createElement("div"); menu.className = "menu"; menuFor = field;
  const addRow = (r, before) => {
    const d = document.createElement("div"); d.textContent = r.text;
    if (r.cls) d.className = r.cls;
    const sm = document.createElement("small"); sm.textContent = r.sub; d.append(sm);
    d.addEventListener("mousedown", (e) => {
      if (!e.isTrusted) return;
      e.preventDefault();
      // A row holding more rows opens them in its place; the list stays up.
      if (r.more) { const at = d.nextSibling; d.remove(); r.more.forEach((x) => addRow(x, at)); return; }
      hideMenu(); if (r.after) r.after(); post(r.msg);
    });
    menu.insertBefore(d, before || null);
  };
  rows.forEach((r) => addRow(r));
  ui().appendChild(menu);
  enter(menu, "page_messages", [{ opacity: 0, transform: "scale(.98)", transformOrigin: "0 0" }, { opacity: 1, transform: "none", transformOrigin: "0 0" }], 110);
  // Follow the field while the page slides it into place (Google's password step) or scrolls, without forcing layout when stationary.
  const m = menu;
  let lastBox = "";
  const place = () => {
    if (menu !== m) return;
    if (!field.isConnected) return hideMenu();
    const r = field.getBoundingClientRect();
    const vis = r.width > 0 || r.height > 0;
    const key = vis ? `${r.left | 0},${r.top | 0},${r.bottom | 0},${innerHeight}` : "h";
    if (key !== lastBox) {
      lastBox = key;
      m.style.display = vis ? "" : "none";
      if (vis) {
        m.style.left = Math.max(r.left, 4) + "px";
        m.style.top = r.bottom + 4 + "px";
        if (r.bottom + 4 + m.offsetHeight > innerHeight && r.top > m.offsetHeight + 4) m.style.top = r.top - m.offsetHeight - 4 + "px";
        // A frame hardly taller than its boxes (Schwab): over the box, whole, until you type.
        else if (frame && r.bottom + 4 + m.offsetHeight > innerHeight) m.style.top = Math.max(4, innerHeight - m.offsetHeight - 4) + "px";
      }
    }
    requestAnimationFrame(place);
  };
  place();
}
document.addEventListener("focusin", (e) => {
  const f = deepTarget(e);
  if (!(f instanceof HTMLInputElement)) return;
  lastField = f;
  if (f.getRootNode() !== document) shadowLogin = true;
  if (!e.isTrusted) return;
  // A one-time-code box: Valerie answers only when this site's saved login has a code key.
  if (codeField(f)) { if (!askedCodes) { askedCodes = true; post({ t: "otp_field" }); } else if (codeLogins.length) showCodes(f); return; }
  // A login the page-wide check can't see (inside a web component): ask for its accounts now.
  askFor(f);
  if (autoIndex >= 0 && loginField(f)) autoFill();
  if (accounts.length && loginField(f) && !autoFilling) showAccounts(f);
}, true);
// ---------- one-time codes: offer a saved login's code in the site's code box; only the digits ever arrive ----------
let codeLogins = [], codeNonce = null, askedCodes = false;
const CODE_NAME = /one.?time|\b(otp|totp|2fa|mfa|pin|passcode)\b|two.?factor|verif|auth\w*.?code|security.?code|(^|[\s_-])code($|[\s_-])|^code/i;
const NOT_CODE = /promo|coupon|discount|gift|voucher|zip|postal|post.?code|referr|invite|captcha|country|area|phone|currency|lang/i;
const numericHint = (f) => /^(tel|number)$/i.test(f.type) || f.inputMode === "numeric" || /\\d|0-9/.test(f.pattern || "");
// Single-digit boxes in a row (one per digit): the ones next to `f`, first to last.
function digitBoxes(f) {
  let box = f.parentElement;
  for (let up = 0; box && up < 4; up++, box = box.parentElement) {
    const all = [...box.querySelectorAll("input")].filter((i) => i.maxLength === 1 && visible(i));
    if (all.length >= 6) return all.length <= 8 ? all : [];
  }
  return [];
}
function codeField(f) {
  if (!(f instanceof HTMLInputElement) || f.readOnly || f.disabled) return false;
  const ac = (f.getAttribute("autocomplete") || "").toLowerCase();
  if (/\bone-time-code\b/.test(ac)) return true;
  if (!/^(text|tel|number|)$/i.test(f.type) || /username|email|cc-|postal|street|address/.test(ac)) return false;
  if (f.maxLength === 1) return numericHint(f) && digitBoxes(f).length >= 6;
  const words = [f.name, f.id, f.placeholder, f.getAttribute("aria-label"), f.labels && f.labels[0] && f.labels[0].textContent].filter(Boolean).join(" ").slice(0, 300);
  const short = f.maxLength === -1 || (f.maxLength >= 6 && f.maxLength <= 10);
  return short && CODE_NAME.test(words) && !NOT_CODE.test(words);
}
function showCodes(field) {
  if (!codeLogins.length) return hideMenu();
  showMenu(field, codeLogins.map((a, i) => ({ text: tr("One-time code") + " · " + (a.shown || a.username || "(no username)"), sub: "Valerie · " + a.vault, msg: { t: "fill_code", index: i, nonce: codeNonce } })));
}
function fillCode(code) {
  code = String(code);
  const f = lastField;
  if (!/^\d{6,8}$/.test(code) || !f || !f.isConnected || !codeField(f)) return;
  const boxes = f.maxLength === 1 ? digitBoxes(f) : [];
  if (boxes.length >= code.length) return boxes.slice(0, code.length).forEach((b, i) => setVal(b, code[i]));
  setVal(f, code);
}
document.addEventListener("mousedown", (e) => {
  const f = deepTarget(e);
  if (e.isTrusted && codeLogins.length && !menu && f === deepActive() && codeField(f)) showCodes(f);
}, true);
// Only hide if focus really left: a step change blurs the old field and focuses the new one within this delay.
document.addEventListener("focusout", () => { if (menu) setTimeout(() => { if (deepActive() !== menuFor) hideMenu(); }, 150); }, true);
// Clicking a field that already has focus (no focusin) still brings the list back.
document.addEventListener("mousedown", (e) => {
  const f = deepTarget(e);
  if (!e.isTrusted || menu || f !== deepActive() || !loginField(f)) return;
  if (accounts.length) showAccounts(f); else askFor(f);
}, true);
function setVal(el, v) {
  if (!el || v == null) return;
  el.focus(); valueSetter.call(el, v);
  el.dispatchEvent(new Event("input", { bubbles: true })); el.dispatchEvent(new Event("change", { bubbles: true }));
}
function fill(user, pw) {
  const pwField = lastField && lastField.type === "password" ? lastField : pwFields()[0];
  const userField = pwField ? userFieldFor(pwField) : lastField;
  if (userField && userField !== pwField) setVal(userField, user);
  if (pwField) setVal(pwField, pw);
}
// Multi-step logins ask for the username on one page and the password on the next.
document.addEventListener("input", (e) => {
  const f = deepTarget(e);
  if (e.isTrusted && f instanceof HTMLInputElement && f.type !== "password" && loginField(f)) {
    try { sessionStorage.setItem("__valerie_user", f.value); } catch (_) {}
    if (frame) hideMenu();
  }
}, true);
// The password can be in another frame than the username (Apple Music), so Valerie keeps the last one typed on the page.
document.addEventListener("change", (e) => {
  const f = deepTarget(e);
  if (e.isTrusted && f instanceof HTMLInputElement && f.type !== "password" && loginField(f) && f.value.length < 320) post({ t: "login_name", username: f.value });
}, true);
let lastSent = "";
function captureCredential(scope) {
  const filled = [...((scope && scope !== document && scope.querySelectorAll) ? scope.querySelectorAll("input[type=password]") : pwFields())].filter((p) => p.value);
  // A change-password form (current, new, confirm): the new one is what to save.
  const pw = filled.find((p) => /\bnew-password\b/i.test(p.autocomplete || "")) || (filled.length > 1 ? filled[filled.length - 1] : filled[0]);
  if (!pw) return;
  const uf = userFieldFor(pw);
  let username = uf && uf.value;
  if (!username) try { username = sessionStorage.getItem("__valerie_user") || ""; } catch (_) { username = ""; }
  const key = username + "\u0000" + pw.value;
  if (key === lastSent) return;
  lastSent = key;
  post({ t: "credential", username, password: pw.value });
}
document.addEventListener("submit", (e) => captureCredential(e.target), true);
document.addEventListener("click", (e) => {
  if (!e.isTrusted) return;
  const t = deepTarget(e), b = t.closest && t.closest("button, input[type=submit], input[type=image], input[type=button], [role=button], a");
  // A link sends a login too when it leads nowhere by itself (163.com, Douban).
  if (b && b.tagName === "A" && b.getAttribute("role") !== "button" && !/^(#.*|javascript:.*|)$/i.test((b.getAttribute("href") || "").trim())) return;
  if (b && pwFields().some((p) => p.value)) captureCredential(b.form || document);
}, true);
document.addEventListener("keydown", (e) => {
  const t = deepTarget(e);
  if (e.key === "Enter" && t instanceof HTMLInputElement && t.type === "password" && t.value) captureCredential(t.form || document);
}, true);
// Watch for login forms that appear later, but only when an input/form element is actually added (not on text/timer ticks).
let loginTimer = 0;
const addedInput = (muts) => {
  for (const m of muts) {
    for (const n of m.addedNodes) {
      if (n.nodeType !== 1) continue;
      if (n.tagName === "INPUT" || n.tagName === "FORM" || (n.querySelector && n.querySelector("input"))) return true;
    }
  }
  return false;
};
const loginWatch = new MutationObserver((muts) => {
  if (loginTimer || !addedInput(muts)) return;
  loginTimer = setTimeout(() => { loginTimer = 0; checkLogin(); }, 500);
});
const watchLogin = () => {
  if (reportedForm || document.hidden) return loginWatch.disconnect();
  loginWatch.observe(document, { childList: true, subtree: true });
  setTimeout(checkLogin, 0);
};
if (!frame) {
watchLogin();
document.addEventListener("visibilitychange", watchLogin);
}

// ---------- "Fill In" from the command bar: any saved login, in the sign-in boxes that are here ----------
// 3: the box you were in, 2: a password box, 1: only a username box (the first step of two), 0: none.
function loginSpot() {
  if (sandboxed) return 0;
  if (!pwFields().length) shadowLogin = true;
  const here = lastField && lastField.isConnected && visible(lastField) && loginField(lastField);
  if (here) return 3;
  return pwFields().length ? 2 : allInputs().some((i) => visible(i) && loginField(i)) ? 1 : 0;
}
// Says what it filled: "password", "username" or "".
function fillHere(user, pw) {
  if (sandboxed) return "";
  const p = lastField && lastField.type === "password" && visible(lastField) ? lastField : pwFields()[0];
  const here = lastField && lastField.isConnected && visible(lastField) && loginField(lastField) ? lastField : null;
  const u = p ? userFieldFor(p) : here || allInputs().find((i) => visible(i) && loginField(i));
  if (u && u !== p && user) setVal(u, user);
  if (p) setVal(p, pw);
  return p ? "password" : u && user ? "username" : "";
}

return {
  accounts: (list, nonce, auto, remember) => {
    accounts = list; fillNonce = nonce; autoIndex = Number.isInteger(auto) ? auto : -1; remembers = !!remember;
    if (autoIndex >= 0) autoFill();
    const f = deepActive(); if (loginField(f) && !(autoIndex >= 0 && f.value)) showAccounts(f);
  },
  codes: (list, nonce) => { codeLogins = list; codeNonce = nonce; const f = deepActive(); if (codeField(f)) showCodes(f); },
  fill, fillCode, loginSpot, fillHere, hideMenu,
};
}
