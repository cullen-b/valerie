// Injected into every page as (function (CFG) { ... })(config). Pages can see and call this; it only talks to the
// browser through a whitelist of harmless messages.
if (window.__valerie || window.top !== window) return;
// Valerie's own timers, apart from the page's: an agent's click waits only for those that the page starts (WATCH_JS).
const setTimeout = window.setTimeout.bind(window);

// ---------- WebMCP: tools a page offers agents (navigator.modelContext), for page_tools and use_page_tool ----------
// Runs before the page's own scripts. Where the browser has its own navigator.modelContext, tools still reach it too.
if (CFG.page_tools) (function webMcp() {
  const tools = new Map(), native = navigator.modelContext;
  const add = (t) => { if (t && typeof t.name === "string" && typeof t.execute === "function") tools.set(t.name, t); };
  const pass = (fn, args) => { try { return native && typeof native[fn] === "function" ? native[fn].apply(native, args) : undefined; } catch (e) { return undefined; } };
  // An EventTarget, with the reading methods some WebMCP libraries expect, so a page's own copy that finds this one works.
  const api = Object.assign(new EventTarget(), {
    listTools() { return window.__valerieWebMcp ? window.__valerieWebMcp.list() : []; },
    callTool(name, input) { return window.__valerieWebMcp.call(name, input); },
    provideContext(ctx) { tools.clear(); for (const t of (ctx && ctx.tools) || []) add(t); return pass("provideContext", [ctx]); },
    registerTool(t) { add(t); const r = pass("registerTool", [t]); return r || { unregister: () => tools.delete(t && t.name) }; },
    unregisterTool(name) { tools.delete(name); return pass("unregisterTool", [name]); },
    clearContext() { tools.clear(); return pass("clearContext", []); },
  });
  try { Object.defineProperty(navigator, "modelContext", { value: api, configurable: true, enumerable: true }); } catch (e) { return; }
  // Forms that name themselves as tools (toolname, tooldescription, toolparamdescription on their fields).
  const forms = () => [...document.querySelectorAll("form[toolname]")];
  const fieldsOf = (f) => [...f.elements].filter((e) => e.name && !/^(submit|button|reset|image|hidden)$/.test(e.type || ""));
  const schemaOf = (f) => {
    const props = {}, required = [];
    for (const e of fieldsOf(f)) {
      const label = e.getAttribute("toolparamdescription") || (e.labels && e.labels[0] && e.labels[0].innerText.trim()) || e.placeholder || "";
      props[e.name] = { type: e.type === "checkbox" ? "boolean" : e.type === "number" || e.type === "range" ? "number" : "string", ...(label ? { description: label } : {}) };
      if (e.tagName === "SELECT") props[e.name].enum = [...e.options].map((o) => o.value);
      if (e.required && !required.includes(e.name)) required.push(e.name);
    }
    return { type: "object", properties: props, required };
  };
  window.__valerieWebMcp = {
    list() {
      const out = [...tools.values()].map((t) => ({ name: t.name, description: String(t.description || ""), inputSchema: t.inputSchema || { type: "object" }, ...(t.annotations ? { annotations: t.annotations } : {}) }));
      for (const f of forms()) out.push({ name: f.getAttribute("toolname"), description: f.getAttribute("tooldescription") || "", inputSchema: schemaOf(f), form: true });
      return out;
    },
    async call(name, input) {
      const t = tools.get(name);
      if (t) return await t.execute(input || {}, { requestUserInteraction: async (cb) => cb() });
      const f = forms().find((x) => x.getAttribute("toolname") === name);
      if (!f) throw new Error("this page has no tool called " + name + " (page_tools lists them)");
      for (const e of fieldsOf(f)) {
        if (!(e.name in (input || {}))) continue;
        const v = input[e.name];
        if (e.type === "checkbox") e.checked = v === true || v === "true";
        else if (e.type === "radio") e.checked = String(v) === e.value;
        else e.value = String(v);
        e.dispatchEvent(new Event("input", { bubbles: true })); e.dispatchEvent(new Event("change", { bubbles: true }));
      }
      if (!f.hasAttribute("toolautosubmit")) return "Filled in the form “" + name + "”. It asks to be sent by a person or a click: press its submit button with click to send it.";
      f.requestSubmit ? f.requestSubmit() : f.submit();
      return "Filled in and sent the form “" + name + "”.";
    },
  };
})();

// ---------- tabs nobody sees (an agent's): animation frames from a timer while hidden ----------
// Hidden pages get no animation frames, so editors, lists and charts that draw in one (Monaco) show nothing to an
// agent's screenshot or read_page. Here frames come from a timer, about 20 a second, only while the page is hidden.
let timerFramesOn = false;
function timerFrames() {
  if (timerFramesOn || !window.requestAnimationFrame) return false;
  timerFramesOn = true;
  const realRaf = window.requestAnimationFrame.bind(window), realCancel = window.cancelAnimationFrame.bind(window);
  const timers = new Map();
  let next = 1e9;
  window.requestAnimationFrame = function requestAnimationFrame(cb) {
    if (document.visibilityState !== "hidden") return realRaf(cb);
    const id = ++next;
    timers.set(id, setTimeout(() => { timers.delete(id); cb(performance.now()); }, 50));
    return id;
  };
  window.cancelAnimationFrame = function cancelAnimationFrame(id) {
    if (timers.has(id)) { clearTimeout(timers.get(id)); timers.delete(id); } else realCancel(id);
  };
  return true;
}
if (CFG.unseen_tab) timerFrames();

// Hidden pages stop working out what's in view after they load, so feeds never load more and lazy content never
// shows. While hidden, observed targets are measured on a timer and the page hears of changes, as the browser would
// tell it; while seen, the browser's own observer does it.
function timerObservers() {
  const Native = window.IntersectionObserver;
  if (typeof Native !== "function") return;
  const own = new WeakMap(), live = new Set();
  let ticking = false;
  const box = (x, y, w, h) => new DOMRectReadOnly(x, y, w, h);
  const step = (obs, ratio, hit) => (hit ? (obs.thresholds.length ? obs.thresholds : [0]).filter((t) => ratio >= t).length : 0);
  const keyOf = (obs, entry) => entry.isIntersecting + ":" + step(obs, entry.intersectionRatio, entry.isIntersecting);
  const entry = (o) => {
    const e = Object.create(window.IntersectionObserverEntry ? IntersectionObserverEntry.prototype : Object.prototype);
    for (const k in o) Object.defineProperty(e, k, { value: o[k], enumerable: true });
    return e;
  };
  const margin = (m, w, h) => {
    const [t, r = t, b = t, l = r] = String(m || "0px").trim().split(/\s+/);
    const px = (v, size) => (String(v).endsWith("%") ? (parseFloat(v) / 100) * size : parseFloat(v) || 0);
    return { t: px(t, h), r: px(r, w), b: px(b, h), l: px(l, w) };
  };
  const measure = (obs, target) => {
    const W = target.ownerDocument.defaultView, root = obs.root && obs.root.nodeType === 1 ? obs.root : null;
    const rb = root ? root.getBoundingClientRect() : { left: 0, top: 0, right: W.innerWidth, bottom: W.innerHeight, width: W.innerWidth, height: W.innerHeight };
    const m = margin(obs.rootMargin, rb.width, rb.height);
    const L = rb.left - m.l, T = rb.top - m.t, R = rb.right + m.r, B = rb.bottom + m.b;
    const tr = target.getBoundingClientRect();
    const drawn = target.isConnected && target.getClientRects().length > 0 && (!root || root.contains(target));
    let il = Math.max(tr.left, L), it = Math.max(tr.top, T), ir = Math.min(tr.right, R), ib = Math.min(tr.bottom, B);
    // Clipped by the scrolling boxes between the target and the root.
    for (let n = target.parentElement; drawn && n && n !== root && n !== W.document.documentElement && n !== W.document.body; n = n.parentElement) {
      const s = W.getComputedStyle(n);
      if (s.overflowX === "visible" && s.overflowY === "visible") continue;
      const q = n.getBoundingClientRect();
      il = Math.max(il, q.left); it = Math.max(it, q.top); ir = Math.min(ir, q.right); ib = Math.min(ib, q.bottom);
    }
    const hit = drawn && ir >= il && ib >= it, area = tr.width * tr.height;
    const ratio = !hit ? 0 : area > 0 ? Math.min(1, ((ir - il) * (ib - it)) / area) : 1;
    return { key: hit + ":" + step(obs, ratio, hit), entry: entry({ time: performance.now(), target, rootBounds: box(L, T, R - L, B - T),
      boundingClientRect: box(tr.x, tr.y, tr.width, tr.height), intersectionRect: hit ? box(il, it, ir - il, ib - it) : box(0, 0, 0, 0), intersectionRatio: ratio, isIntersecting: hit }) };
  };
  const tell = (obs, entries) => {
    try { own.get(obs).callback.call(obs, entries, obs); } catch (err) { setTimeout(() => { throw err; }); }
  };
  const tick = () => {
    if (ticking || document.visibilityState !== "hidden") return;
    ticking = true;
    setTimeout(function run() {
      if (document.visibilityState !== "hidden" || !live.size) { ticking = false; return; }
      for (const obs of live) {
        const fresh = [], targets = own.get(obs).targets;
        for (const [t, last] of targets) {
          const m = measure(obs, t);
          if (m.key !== last) { targets.set(t, m.key); fresh.push(m.entry); }
        }
        if (fresh.length) tell(obs, fresh);
      }
      if (live.size && document.visibilityState === "hidden") setTimeout(run, 250);
      else ticking = false;
    }, 250);
  };
  document.addEventListener("visibilitychange", () => { if (document.visibilityState === "hidden" && live.size) tick(); });
  class IntersectionObserver extends Native {
    constructor(callback, options) {
      if (typeof callback !== "function") throw new TypeError("IntersectionObserver needs a callback function");
      // What the browser reports goes through too, less anything the page has already heard from the timer.
      super((entries) => {
        const targets = own.get(this).targets;
        const fresh = entries.filter((e) => {
          if (!targets.has(e.target)) return true;
          const k = keyOf(this, e);
          if (targets.get(e.target) === k) return false;
          targets.set(e.target, k);
          return true;
        });
        if (fresh.length) tell(this, fresh);
      }, options);
      own.set(this, { callback, targets: new Map() });
    }
    observe(target) {
      super.observe(target);
      const targets = own.get(this).targets;
      if (!targets.has(target)) targets.set(target, null);
      live.add(this);
      tick();
    }
    unobserve(target) {
      super.unobserve(target);
      const targets = own.get(this).targets;
      targets.delete(target);
      if (!targets.size) live.delete(this);
    }
    disconnect() {
      super.disconnect();
      own.get(this).targets.clear();
      live.delete(this);
    }
  }
  window.IntersectionObserver = IntersectionObserver;
}
if (CFG.unseen_tab) timerObservers();

// ---------- our styles in the page (dark mode, hidden cookie banners, find highlights, site CSS) ----------
// A site whose CSP only lets its own styles in (Slack's checkout, banks) blocks a <style> we add and fires "error" at it,
// which some pages treat as a crash. We hide that event and, with pages.strict_sites: adapt, move our styles into
// constructed sheets, which CSP doesn't block; with off, such sites just go without them.
const pageSheets = new Map(), PageSheet = window.CSSStyleSheet;
let strictSite = false;
function adoptPageStyle(id, css) {
  if (((cfg.pages || {}).strict_sites || "adapt") !== "adapt" || !PageSheet) return;
  try {
    let s = pageSheets.get(id);
    if (!s) { s = new PageSheet(); pageSheets.set(id, s); document.adoptedStyleSheets = [...document.adoptedStyleSheets, s]; }
    s.replaceSync(css);
  } catch (_) {}
}
function setPageStyle(id, css, inHead) {
  const st = document.getElementById(id), sheet = pageSheets.get(id);
  if (!css) {
    if (st) st.remove();
    if (sheet) { pageSheets.delete(id); try { document.adoptedStyleSheets = document.adoptedStyleSheets.filter((x) => x !== sheet); } catch (_) {} }
    return;
  }
  if (strictSite) return adoptPageStyle(id, css);
  if (st) { if (st.textContent !== css) st.textContent = css; return; }
  const el = document.createElement("style"); el.id = id; el.textContent = css;
  ((inHead && document.head) || document.documentElement).appendChild(el);
}
function hasPageStyle(id) { return !!document.getElementById(id) || pageSheets.has(id); }
addEventListener("error", (e) => {
  const t = e.target;
  if (!t || t.nodeName !== "STYLE" || !/^__valerie_/.test(t.id || "")) return;
  e.stopImmediatePropagation();
  strictSite = true;
  for (const st of document.querySelectorAll("style[id^='__valerie_']")) { const css = st.textContent; st.remove(); adoptPageStyle(st.id, css); }
}, true);

// ---------- the console, kept for an agent checking a page it built (read_console) ----------
const consoleKept = [];
(() => {
  const keep = (level, parts) => {
    try {
      consoleKept.push({ level, text: parts.map(logText).join(" ").slice(0, 1000), at: Date.now() });
      if (consoleKept.length > 300) consoleKept.shift();
    } catch (_) {}
  };
  for (const level of ["log", "info", "warn", "error", "debug"]) {
    const orig = console[level];
    if (typeof orig === "function") console[level] = function (...a) { keep(level, a); return orig.apply(this, a); };
  }
  addEventListener("error", (e) => {
    const t = e.target;
    if (t && t !== window && (t.src || t.href)) keep("error", ["Failed to load " + (t.src || t.href)]);
    else keep("error", [String(e.message || "Error") + (e.filename ? ` (${e.filename}:${e.lineno})` : "")]);
  }, true);
  addEventListener("unhandledrejection", (e) => keep("error", ["Unhandled promise rejection:", e.reason]));
})();

// ---------- the page's requests, kept for an agent debugging it (read_network) ----------
// Recording bodies, once an agent asks, lasts through reloads in that tab. With network_log: when_asked, fetch and XHR
// are left as the page's own until an agent first reads the tab (some sites and bot checks notice them replaced).
const tabFlag = (k) => { try { return sessionStorage.getItem(k) === "1"; } catch (_) { return false; } };
const netKept = [], net = { on: false, bodies: tabFlag("valerie-net-bodies") };
function startNetwork(late) {
  if (net.on) return;
  net.on = true;
  const add = (e) => { netKept.push(e); if (netKept.length > 500) netKept.shift(); return e; };
  const clip = (v, n) => (typeof v === "string" ? v.slice(0, n) : undefined);
  const textual = (ct) => /json|text|xml|javascript|graphql|form-urlencoded/.test(ct || "");
  const abs = (u) => { try { return new URL(String(u), location.href).href; } catch (_) { return String(u); } };
  const failed = "failed (offline, blocked, cross-site refused or cancelled)";
  const origFetch = window.fetch;
  if (typeof origFetch === "function") {
    window.fetch = function (input, init) {
      const req = input instanceof Request ? input : null;
      const e = add({ kind: "fetch", method: String((init && init.method) || (req && req.method) || "GET").toUpperCase(), url: abs(req ? req.url : input), at: Date.now(), status: null });
      if (net.bodies && init && typeof init.body === "string") e.request_body = clip(init.body, 2000);
      const p = origFetch.apply(this, arguments);
      p.then((r) => {
        e.ms = Date.now() - e.at; e.status = r.status; e.type = r.headers.get("content-type") || "";
        if (net.bodies && textual(e.type)) r.clone().text().then((t) => { e.response_body = clip(t, 4000); }, () => {});
      }, (err) => { e.ms = Date.now() - e.at; e.error = err && err.name === "AbortError" ? "cancelled" : failed; });
      return p;
    };
  }
  const xhrs = new WeakMap(), XO = XMLHttpRequest.prototype.open, XS = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function (method, url) { xhrs.set(this, { kind: "xhr", method: String(method).toUpperCase(), url: abs(url) }); return XO.apply(this, arguments); };
  XMLHttpRequest.prototype.send = function (body) {
    const e = xhrs.get(this);
    if (e) {
      add(e); e.at = Date.now(); e.status = null;
      if (net.bodies && typeof body === "string") e.request_body = clip(body, 2000);
      this.addEventListener("loadend", () => {
        e.ms = Date.now() - e.at; e.status = this.status || null; if (!this.status) e.error = failed;
        e.type = this.getResponseHeader("content-type") || "";
        if (net.bodies && textual(e.type) && (this.responseType === "" || this.responseType === "text")) e.response_body = clip(this.responseText, 4000);
      });
    }
    return XS.apply(this, arguments);
  };
  // Scripts, styles, images and the like (fetch and XHR are covered above, with their status).
  try {
    const t0 = performance.timeOrigin || Date.now();
    const seen = (entries, all) => {
      for (const r of entries) {
        if (!all && (r.initiatorType === "fetch" || r.initiatorType === "xmlhttprequest")) continue;
        const broke = netKept.find((e) => e.url === r.name && e.error && e.ms == null);
        if (broke) { broke.ms = Math.round(r.duration); continue; }
        add({ kind: r.initiatorType || "other", method: "GET", url: r.name, at: Math.round(t0 + r.startTime), ms: Math.round(r.duration),
              status: r.responseStatus || null, size: r.transferSize || undefined });
      }
    };
    // Started after the page loaded: what it fetched before is only in the browser's timing list (fetch and XHR too).
    if (late) seen(performance.getEntriesByType("resource"), true);
    new PerformanceObserver((list) => seen(list.getEntries(), false)).observe({ type: "resource", buffered: !late });
  } catch (_) {}
  // WebKit gives files no status, so ones that didn't load are marked from their error event.
  addEventListener("error", (ev) => {
    const t = ev.target, u = t && t !== window && (t.currentSrc || t.src || t.href);
    if (!u) return;
    const e = netKept.find((x) => x.url === u && !x.error && x.kind !== "fetch" && x.kind !== "xhr");
    if (e) e.error = "didn't load"; else add({ kind: (t.tagName || "other").toLowerCase(), method: "GET", url: abs(u), at: Date.now(), status: null, error: "didn't load" });
  }, true);
}
if (CFG.network_log === "always" || (CFG.network_log === "when_asked" && tabFlag("valerie-net-log"))) startNetwork(false);
function networkRows(o) {
  o = o || {};
  if (o.bodies && !net.bodies) { net.bodies = true; try { sessionStorage.setItem("valerie-net-bodies", "1"); } catch (_) {} }
  const kinds = o.kinds && o.kinds.length ? o.kinds : null, now = Date.now();
  return netKept.filter((e) => (!o.filter || e.url.includes(o.filter) || (e.response_body || "").includes(o.filter)) &&
      (!o.failed || e.error || e.status >= 400) && (!kinds || kinds.includes(e.kind)))
    .slice(-(o.limit || 100))
    .map((e) => ({ kind: e.kind, method: e.method, url: e.url.slice(0, 500), status: e.status, ms: e.ms, size: e.size, type: e.type || undefined,
                   error: e.error, seconds_ago: Math.round((now - e.at) / 1000), request_body: e.request_body, response_body: e.response_body }));
}

// ---------- notifications from websites: shown by the computer, once you've allowed the site ----------
// WebKit gives apps like Valerie no working Notification, so pages get this one; Valerie decides per site.
const notifyHooks = { permission() {}, clicked() {} };
(() => {
  const site = location.hostname.replace(/^www\./, "").toLowerCase();
  const state = () => {
    const n = cfg.notifications || {}, s = (n.sites || {})[site];
    return s || (n.policy === "allow" ? "granted" : n.policy === "deny" ? "denied" : "default");
  };
  const live = new Map(), waiting = [];
  let seq = 0;
  class Notification extends EventTarget {
    constructor(title, options = {}) {
      super();
      Object.assign(this, { title: String(title), body: String(options.body || ""), tag: options.tag || "", icon: options.icon || "",
        data: options.data === undefined ? null : options.data, silent: !!options.silent, onclick: null, onshow: null, onclose: null, onerror: null });
      this._id = ++seq;
      if (state() !== "granted") { setTimeout(() => this._fire("error")); return; }
      live.set(this._id, this);
      if (live.size > 50) live.delete(live.keys().next().value);
      post({ t: "notify", id: this._id, title: this.title.slice(0, 200), body: this.body.slice(0, 500), silent: this.silent });
      setTimeout(() => this._fire("show"));
    }
    _fire(type) { const e = new Event(type), h = this["on" + type]; if (typeof h === "function") h.call(this, e); this.dispatchEvent(e); }
    close() { if (live.delete(this._id)) this._fire("close"); }
    static get permission() { return state(); }
    static get maxActions() { return 0; }
    static requestPermission(callback) {
      return new Promise((resolve) => {
        const done = (v) => { resolve(v); if (typeof callback === "function") callback(v); };
        if (state() !== "default") return done(state());
        waiting.push(done);
        post({ t: "notify_permission" });
      });
    }
  }
  try { Object.defineProperty(window, "Notification", { value: Notification, writable: true, configurable: true }); } catch (_) {}
  // Service-worker notifications (registration.showNotification) go the same way.
  if (window.ServiceWorkerRegistration) {
    ServiceWorkerRegistration.prototype.showNotification = function (title, options) { new Notification(title, options); return Promise.resolve(); };
  }
  if (navigator.permissions && navigator.permissions.query) {
    const query = navigator.permissions.query.bind(navigator.permissions);
    navigator.permissions.query = (d) => d && (d.name === "notifications" || d.name === "push")
      ? Promise.resolve({ state: state() === "default" ? "prompt" : state(), onchange: null, addEventListener() {}, removeEventListener() {} })
      : query(d);
  }
  notifyHooks.permission = (s) => { while (waiting.length) waiting.shift()(s); };
  notifyHooks.clicked = (id) => { const n = live.get(id); if (n) { window.focus(); n._fire("click"); } };
})();

// ---------- camera and microphone: tell Valerie when a page got them, so it can remember you allowed the site ----------
(() => {
  const MD = window.MediaDevices && MediaDevices.prototype, get = MD && MD.getUserMedia;
  if (typeof get !== "function") return;
  Object.defineProperty(MD, "getUserMedia", { writable: true, configurable: true, value: function getUserMedia(c) {
    const p = get.call(this, c);
    p.then(() => post({ t: "media_on" }), () => {});
    return p;
  } });
})();

// ---------- location for websites: from the computer, once you've allowed the site ----------
// WebKit on the Mac gives apps like Valerie a navigator.geolocation that always says "denied", so pages get this one.
const locationHooks = { fix() {} };
(() => {
  if (!CFG.site_location || !window.Geolocation) return;
  const site = location.hostname.replace(/^www\./, "").toLowerCase();
  const state = () => {
    const l = cfg.site_location || {}, here = cfg.location_here, own = (here !== "ask" && here) || (l.sites || {})[site] || l.policy;
    return own === "allow" || own === "granted" ? "granted" : own === "deny" || own === "denied" ? "denied" : "default";
  };
  // Valerie answers in the top page only, and the API is for secure pages only.
  const refused = window !== top || !isSecureContext;
  const once = new Set(), watches = new Map();
  let seq = 0, asking = false, last = null, poll = 0;
  const failure = (code, message) => ({ code, message, PERMISSION_DENIED: 1, POSITION_UNAVAILABLE: 2, TIMEOUT: 3 });
  const later = (f, v) => { if (typeof f === "function") setTimeout(() => f(v)); };
  // A tab out of sight holds its question: nobody could answer it there.
  const ask = () => { if (asking || document.visibilityState !== "visible") return; asking = true; post({ t: "location" }); };
  document.addEventListener("visibilitychange", () => { if (once.size || watches.size) ask(); });
  const need = (ok) => { if (typeof ok !== "function") throw new TypeError("Location needs a success callback"); };
  const define = (name, value) => Object.defineProperty(Geolocation.prototype, name, { value, writable: true, configurable: true });
  define("getCurrentPosition", function (ok, no, options) {
    need(ok);
    const o = options || {};
    if (refused) return later(no, failure(1, "Location isn't available to this frame"));
    if (last && o.maximumAge > 0 && Date.now() - last.timestamp <= o.maximumAge) return later(ok, last);
    const r = { ok, no };
    // The page's timeout counts from when it's allowed, not while you're being asked.
    if (o.timeout >= 0 && o.timeout !== Infinity && state() === "granted") {
      r.timer = setTimeout(() => { once.delete(r); later(no, failure(3, "Timed out finding your location")); }, o.timeout);
    }
    once.add(r);
    ask();
  });
  define("watchPosition", function (ok, no) {
    need(ok);
    const id = ++seq;
    if (refused) { later(no, failure(1, "Location isn't available to this frame")); return id; }
    watches.set(id, { ok, no, seen: "" });
    ask();
    return id;
  });
  define("clearWatch", function (id) { watches.delete(id); });
  if (navigator.permissions && navigator.permissions.query) {
    const query = navigator.permissions.query.bind(navigator.permissions);
    navigator.permissions.query = (d) => d && d.name === "geolocation"
      ? Promise.resolve({ name: "geolocation", state: refused ? "denied" : state() === "default" ? "prompt" : state(), onchange: null, addEventListener() {}, removeEventListener() {} })
      : query(d);
  }
  locationHooks.fix = (r) => {
    asking = false;
    const err = r.error ? failure(r.error, r.message || "") : null;
    const at = err ? null : {
      coords: { latitude: r.latitude, longitude: r.longitude, accuracy: r.accuracy, altitude: r.altitude, altitudeAccuracy: r.altitudeAccuracy, heading: r.heading, speed: r.speed },
      timestamp: r.timestamp,
    };
    if (at) last = at;
    for (const w of once) { clearTimeout(w.timer); err ? later(w.no, err) : later(w.ok, at); }
    once.clear();
    const here = at ? at.coords.latitude + "," + at.coords.longitude : "";
    for (const w of watches.values()) {
      if (err) later(w.no, err);
      else if (w.seen !== here) { w.seen = here; later(w.ok, at); }
    }
    if (err && err.code === 1) watches.clear();
    // Watching asks again every few seconds, so the computer only looks while a tab on screen wants it.
    clearTimeout(poll);
    if (watches.size) poll = setTimeout(ask, 5000);
  };
})();

// ---------- tabs opened in the background don't play audio/video until you first look at them ----------
// A tab Valerie hasn't shown yet is a hidden document. Until it becomes visible (or Valerie says it's shown), play() is
// held (and resumed then); after that, media behaves normally (switching away doesn't pause anything).
let releaseHeld = null;
(() => {
  const C0 = withSite(CFG);
  if (document.visibilityState === "visible") return;
  const realPlay = HTMLMediaElement.prototype.play;
  // WebKit doesn't start a video with sound in a hidden page, and doesn't try again once the page shows.
  const unstarted = () => [...document.querySelectorAll("video[autoplay], audio[autoplay]")].filter((m) => m.paused && !m.ended && !m.played.length);
  if (C0.tabs && C0.tabs.autoplay_in_background) {
    document.addEventListener("visibilitychange", () => { for (const m of unstarted()) realPlay.call(m).catch(() => {}); }, { once: true });
    return;
  }
  const waiting = new Map(); // element -> the [resolve, reject] of each promise play() returned while held
  HTMLMediaElement.prototype.play = function () {
    if (document.visibilityState === "visible" || !releaseHeld) return realPlay.call(this);
    return new Promise((resolve, reject) => waiting.set(this, [...(waiting.get(this) || []), [resolve, reject]]));
  };
  // Media started by the `autoplay` attribute doesn't go through play(): pause it and remember it.
  const onPlay = (e) => {
    const m = e.target;
    if (document.visibilityState !== "visible" && m instanceof HTMLMediaElement && !waiting.has(m)) {
      m.pause();
      waiting.set(m, []);
    }
  };
  document.addEventListener("play", onPlay, true);
  const release = (shown) => {
    if (!releaseHeld || (!shown && document.visibilityState !== "visible")) return;
    releaseHeld = null;
    document.removeEventListener("play", onPlay, true);
    HTMLMediaElement.prototype.play = realPlay;
    for (const m of unstarted()) if (!waiting.has(m)) waiting.set(m, []);
    const held = [...waiting.keys()];
    for (const [m, ps] of waiting) {
      const r = realPlay.call(m);
      r.then(() => ps.forEach((p) => p[0]()), (e) => ps.forEach((p) => p[1](e)));
    }
    waiting.clear();
    // Some players (YouTube) give up on a play() that waited: start what's still paused, unless you've touched the page.
    if (!(cfg.tabs && cfg.tabs.play_when_shown) || !held.length) return;
    let touched = false;
    const touch = () => { touched = true; };
    addEventListener("pointerdown", touch, true); addEventListener("keydown", touch, true);
    for (const ms of [700, 2500]) setTimeout(() => {
      if (!touched) for (const m of held) if (m.isConnected && m.paused && !m.ended) realPlay.call(m).catch(() => {});
    }, ms);
  };
  releaseHeld = release;
  document.addEventListener("visibilitychange", () => release(false));
})();
// Capture natives before page scripts run, so pages can't intercept what we send or fill.
const stringify = JSON.stringify, keysOf = Object.keys, isArray = Array.isArray;
// A file:// page's messages never reach Valerie (wry can't make a request out of a file:// address), so there they go
// as a request for valerie://ipc/?<message>, made with natives captured before the page's own scripts run.
const imgSrc = Object.getOwnPropertyDescriptor(HTMLImageElement.prototype, "src").set, makeEl = Document.prototype.createElement, encUri = encodeURIComponent;
const ipcPost = location.protocol === "file:" ? (m) => imgSrc.call(makeEl.call(document, "img"), "valerie://ipc/?" + encUri(m))
  : window.ipc ? window.ipc.postMessage.bind(window.ipc) : null;
// Our own JSON writer: JSON.stringify would hand each object to a page's Object.prototype.toJSON first, letting the page
// read what Valerie sends (nonces, plugin keys). Strings and numbers go through stringify, which never asks them.
function toJson(v, depth = 0) {
  if (v === null || v === undefined || depth > 20) return "null";
  const t = typeof v;
  if (t === "string" || t === "number" || t === "boolean") return stringify(v);
  if (t !== "object") return "null";
  if (isArray(v)) { let s = "["; for (let i = 0; i < v.length; i++) s += (i ? "," : "") + toJson(v[i], depth + 1); return s + "]"; }
  let s = "{", first = true;
  for (const k of keysOf(v)) { if (v[k] === undefined || typeof v[k] === "function") continue; s += (first ? "" : ",") + stringify(String(k)) + ":" + toJson(v[k], depth + 1); first = false; }
  return s + "}";
}
const post = (o) => { try { (ipcPost || ((m) => window.ipc.postMessage(m)))(toJson(o)); } catch (_) {} };

// ---------- YouTube starts sharp: a bad "stall" it saved earlier mustn't hold new videos at 240p ----------
// The player divides its speed estimate by this (seconds lost per byte); above the cap it would cost more than the connection's own speed.
if (CFG.pages && CFG.pages.youtube_sharp_start && /(^|\.)youtube\.com$/.test(location.hostname)) {
  try {
    const key = "yt-player-bandwidth", saved = JSON.parse(localStorage.getItem(key)), estimate = JSON.parse(saved.data);
    if (estimate.stall > 1e-7) {
      const gaps = (estimate.interruptions || []).map((i) => i.max || 0);
      post({ t: "youtube_stall", stall: estimate.stall, gap_ms: Math.max(0, ...gaps), byterate: estimate.byterate, saved: saved.creation });
      estimate.stall = 1e-7; saved.data = JSON.stringify(estimate);
      localStorage.setItem(key, JSON.stringify(saved));
    }
  } catch (_) {}
}

const valueSetter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set;
const PAGE_ACTIONS = new Set(["scroll_down", "scroll_up", "scroll_left", "scroll_right", "half_page_down", "half_page_up", "top", "bottom", "hints", "hints_new_tab", "copy_mode", "insert", "find"]);
let cfg = withSite(CFG), mode = "normal", buffer = "", bufferTimer = 0;

// ---------- `sites:` settings for this site win over the global ones ----------
function withSite(c) {
  const sites = c.sites || {}, h = location.hostname.toLowerCase();
  const keys = Object.keys(sites).filter((k) => sites[k] && /^https?:/.test(location.href) &&
    (k.includes("://") ? globMatch(k, location.href) : globMatch(k, h) || globMatch("*." + k, h))).sort((a, b) => a.length - b.length);
  if (!keys.length) return c;
  const s = Object.assign({}, ...keys.map((k) => sites[k])), out = { ...c };
  if (s.autoplay != null) out.tabs = { ...c.tabs, autoplay_in_background: s.autoplay };
  if (s.vim != null) out.vim = { ...c.vim, enabled: s.vim };
  if (s.links) out.links = { ...c.links, ...s.links };
  if (s.cookie_banners) out.privacy = { ...c.privacy, cookie_banners: s.cookie_banners };
  if (s.dark_mode) out.site_dark = s.dark_mode;
  if (s.location) out.location_here = s.location;
  if (s.hints) out.hint_pins = s.hints;
  if (s.pdf_viewer != null || s.strict_sites) {
    out.pages = { ...c.pages };
    if (s.pdf_viewer != null) out.pages.pdf_viewer = s.pdf_viewer;
    if (s.strict_sites) out.pages.strict_sites = s.strict_sites;
  }
  return out;
}

// ---------- redirect rules: a page that matches one is replaced before it shows (links clicked on pages) ----------
(() => {
  const captures = (pat, text) => {
    const re = new RegExp("^" + pat.split("*").map((p) => p.replace(/[.+?^${}()|[\]\\]/g, "\\$&")).join("(.*?)") + "$", "i");
    const m = re.exec(text); return m ? m.slice(1) : null;
  };
  for (const r of cfg.redirects || []) {
    if (r.site && !pluginMatches([r.site])) continue;
    const caps = captures(r.from, location.href);
    if (!caps) continue;
    let i = 0; const to = r.to.replace(/\*/g, () => caps[i++] || "");
    if (to !== location.href && !captures(r.from, to) && /^https?:\/\//.test(to)) { location.replace(to); break; }
  }
})();

// ---------- key sequences: after the first key of one, the next key pressed here goes to Valerie ----------
let seqUntil = 0;
function nextKey() { seqUntil = performance.now() + 2000; }
function keyName(e) {
  const k = e.code.replace(/^Key/, "").replace(/^Digit/, "").replace(/^Arrow/, "");
  return [e.metaKey && "Cmd", e.ctrlKey && "Ctrl", e.altKey && "Alt", e.shiftKey && "Shift", k].filter(Boolean).join("+");
}
addEventListener("keydown", (e) => {
  if (!seqUntil || !e.isTrusted || ["Meta", "Control", "Alt", "Shift"].includes(e.key)) return;
  const live = performance.now() < seqUntil; seqUntil = 0;
  if (!live) return;
  e.preventDefault(); e.stopImmediatePropagation();
  post({ t: "seq_key", key: keyName(e) });
}, true);

// ---------- the mouse's back and forward buttons ----------
addEventListener("mouseup", (e) => {
  if (!e.isTrusted || (e.button !== 3 && e.button !== 4)) return;
  const m = cfg.mouse || {}, a = e.button === 3 ? m.back_button : m.forward_button;
  if (a == null) return;
  e.preventDefault(); e.stopImmediatePropagation(); run(a);
}, true);

// ---------- shadow-DOM UI host (hints, find bar, toasts) ----------
let shadow = null;
function ui() {
  if (shadow && shadow.host.isConnected) return shadow;
  const host = document.createElement("valerie-ui");
  host.style.cssText = "all: initial; position: fixed; inset: 0; pointer-events: none; z-index: 2147483647;";
  (document.documentElement || document.body).appendChild(host);
  shadow = host.attachShadow({ mode: "closed" });
  const st = document.createElement("style");
  st.textContent = `
    * { font: 600 11px/1 -apple-system, system-ui, sans-serif; }
    .hint { position: fixed; left: 0; top: 0; will-change: transform; padding: 2px 4px; border-radius: 4px; background: ${cfg.accent || "#9d8cff"}; color: #fff;
            letter-spacing: .5px; box-shadow: 0 2px 6px rgba(0,0,0,.35); text-transform: uppercase; }
    .hint .typed { opacity: .45; }
    .hint.cl { color: #15151c; }
    .cz { position: fixed; border-radius: 3px; background: color-mix(in srgb, var(--c) 13%, transparent); box-shadow: inset 0 0 0 1.5px color-mix(in srgb, var(--c) 75%, transparent); }
    .cz.from { background: color-mix(in srgb, var(--c) 32%, transparent); box-shadow: inset 0 0 0 2.5px var(--c); }
    .toast { position: fixed; left: 50%; bottom: 28px; transform: translateX(-50%); padding: 9px 14px; border-radius: 10px;
             background: rgba(24,24,32,.92); color: #fff; font-size: 12.5px; font-weight: 500; transition: opacity .2s; box-shadow: 0 8px 24px rgba(0,0,0,.3); }
    .menu { position: fixed; min-width: 220px; padding: 5px; border-radius: 10px; background: rgba(24,24,32,.97); pointer-events: auto;
            box-shadow: 0 10px 28px rgba(0,0,0,.35); }
    .menu div { padding: 8px 10px; border-radius: 7px; color: #fff; font-weight: 500; font-size: 12.5px; cursor: default; }
    .menu div:hover { background: ${cfg.accent || "#9d8cff"}; }
    .menu div.more { color: rgba(255,255,255,.8); font-weight: 400; }
    .menu small { display: block; color: rgba(255,255,255,.55); font-weight: 400; margin-top: 2px; }
    .save { position: fixed; top: 12px; right: 16px; width: 300px; padding: 14px; border-radius: 12px; background: rgba(24,24,32,.97);
            box-shadow: 0 12px 32px rgba(0,0,0,.35); pointer-events: auto; color: #fff; }
    .save p { font-size: 13px; font-weight: 500; line-height: 1.35; margin: 0 0 10px; }
    .save button { all: unset; padding: 6px 11px; margin-right: 6px; border-radius: 7px; background: rgba(255,255,255,.1); color: #fff; font-size: 12px; }
    .save button.primary { background: ${cfg.accent || "#9d8cff"}; }
    .save.help { top: auto; bottom: 16px; width: 340px; }
    .save.help .who { font-size: 11.5px; font-weight: 600; color: ${cfg.accent || "#9d8cff"}; margin-bottom: 4px; }
    .save.help textarea { all: unset; box-sizing: border-box; display: block; width: 100%; margin: 0 0 10px; padding: 7px 9px; border-radius: 8px;
                          background: rgba(255,255,255,.08); color: #fff; font: 12.5px/1.35 -apple-system, system-ui, sans-serif; white-space: pre-wrap; }
    .find { position: fixed; top: 12px; right: 16px; display: flex; gap: 6px; align-items: center; padding: 6px 10px 6px 8px; border-radius: 10px;
            background: rgba(24,24,32,.94); box-shadow: 0 8px 24px rgba(0,0,0,.3); pointer-events: auto; }
    .find.with-map { right: 78px; }
    .find input { all: unset; width: 220px; padding: 4px 6px; color: #fff; font: 13px -apple-system, system-ui; }
    .find .count { color: rgba(255,255,255,.5); font-weight: 400; font-size: 11.5px; min-width: 52px; text-align: right; }
    .minimap { position: fixed; top: 0; right: 0; width: 64px; height: 100vh; background: rgba(18,18,26,.82); pointer-events: auto;
               box-shadow: -1px 0 0 rgba(255,255,255,.06), -8px 0 24px rgba(0,0,0,.18); cursor: pointer; }
    .pill { position: fixed; bottom: 6px; left: 6px; max-width: 55vw; padding: 5px 9px; border-radius: 8px; background: rgba(24,24,32,.9); color: rgba(255,255,255,.85);
            font-weight: 500; font-size: 11.5px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; box-shadow: 0 4px 14px rgba(0,0,0,.25); }
    .pill.right { left: auto; right: 6px; }
    .find .ask { display: none; padding: 2px 7px; border-radius: 6px; background: ${cfg.accent || "#9d8cff"}; color: #fff; font-size: 11px; white-space: nowrap; }
    .find.question .ask { display: inline-block; }
    .find.question .count { display: none; }
    .find .opt { all: unset; padding: 1px 5px; border-radius: 5px; color: rgba(255,255,255,.45); font-size: 11px; font-weight: 600; cursor: default; user-select: none; }
    .find .opt:hover { color: rgba(255,255,255,.8); }
    .find .opt.on { background: rgba(255,255,255,.18); color: #fff; }
    .find.question .opt { display: none; }
    .find .close { all: unset; display: grid; place-items: center; width: 18px; height: 18px; margin-left: 2px; border-radius: 5px; color: rgba(255,255,255,.45);
                   font-size: 10px; cursor: default; user-select: none; }
    .find .close:hover { background: rgba(255,255,255,.12); color: #fff; }
    .swipe-x { position: fixed; left: 0; top: 50%; width: 38px; height: 38px; border-radius: 50%; display: grid; place-items: center; background: rgba(28,28,32,.82); color: #fff; font: 22px/1 -apple-system, system-ui; pointer-events: none; transition: background .12s; }
    .swipe-x.ready { background: ${cfg.accent || "#9d8cff"}; }
    .loadbar { position: fixed; top: 0; left: 0; height: 2px; width: 0; background: ${cfg.accent || "#9d8cff"}; box-shadow: 0 0 6px ${cfg.accent || "#9d8cff"};
               transition: width 2.5s cubic-bezier(.1,.7,.3,1), opacity .25s; }
    .pick { position: fixed; display: none; border-radius: 4px; background: color-mix(in srgb, ${cfg.accent || "#9d8cff"} 22%, transparent);
            outline: 2px solid ${cfg.accent || "#9d8cff"}; transition: left .06s, top .06s, width .06s, height .06s; }
    .ring { position: fixed; border-radius: 6px; outline: 2px solid ${cfg.accent || "#9d8cff"}; pointer-events: none; }
    .store { all: unset; position: fixed; right: 20px; bottom: 20px; padding: 10px 16px; border-radius: 999px; background: ${cfg.accent || "#9d8cff"}; color: #fff;
             font: 600 14px/1.2 -apple-system, system-ui, sans-serif; box-shadow: 0 8px 24px rgba(0,0,0,.25); pointer-events: auto; cursor: pointer; }
    .store:hover { filter: brightness(1.08); } .store:active { transform: scale(.97); }`;
  styleRoot(shadow, st);
  return shadow;
}
// ---------- small motions (`animations:` switches): transform and opacity only, none in hidden tabs or with reduced motion ----------
const reduceMotion = matchMedia("(prefers-reduced-motion: reduce)"), EASE = "cubic-bezier(.2,.8,.2,1)";
const anim = (k) => !!(cfg.animations && cfg.animations[k]) && document.visibilityState !== "hidden" && !reduceMotion.matches;
function enter(el, k, frames, ms) { if (anim(k)) el.animate(frames, { duration: ms, easing: EASE }); }
// Plays frames, then removes el; it gives up focus and clicks at once. With k's switch off it's removed right away.
function leave(el, k, frames, ms) {
  if (!el.isConnected || el.inert) return;
  if (!anim(k)) return el.remove();
  const a = shadow && shadow.activeElement;
  if (a && el.contains(a)) a.blur();
  el.inert = true; el.style.pointerEvents = "none";
  const gone = () => el.remove();
  el.animate(frames, { duration: ms, easing: "ease-out", fill: "forwards" }).onfinish = gone;
  setTimeout(gone, ms + 50); // hidden tabs may never finish the animation
}
// The save and help prompts slide in from their edge: down from the top, up from the bottom (`.help`).
const promptShift = (box, d) => `translateY(${box.classList.contains("help") ? d : -d}px)`;
function promptIn(box) { ui().appendChild(box); enter(box, "page_messages", [{ opacity: 0, transform: promptShift(box, 10) }, { opacity: 1, transform: "none" }], 180); }
function promptOut(box) { leave(box, "page_messages", [{ opacity: 1, transform: "none" }, { opacity: 0, transform: promptShift(box, 6) }], 140); }
// The user's own ui/page.css, after Valerie's styles in each of its shadow roots (find bar, hints, menus, reader…).
const userStyles = [];
function userStyle() {
  const st = document.createElement("style"); st.className = "valerie-user-css"; st.textContent = cfg.ui_css || "";
  userStyles.push(st); return st;
}
// Constructed sheets, because a site whose CSP gives styles a nonce (Okta) blocks a <style> we add, leaving our UI unstyled.
var SheetCtor = window.CSSStyleSheet, userSheet;
function newSheet(css) { try { const s = new SheetCtor(); s.replaceSync(css); return s; } catch { return null; } }
function styleRoot(root, st) {
  if (userSheet === undefined) userSheet = newSheet(cfg.ui_css || "");
  const s = userSheet && newSheet(st.textContent);
  if (s) try { root.adoptedStyleSheets = [s, userSheet]; return; } catch {}
  root.append(st, userStyle());
}
function applyUserCss() {
  if (userSheet) try { userSheet.replaceSync(cfg.ui_css || ""); } catch {}
  for (const st of userStyles) if (st.textContent !== (cfg.ui_css || "")) st.textContent = cfg.ui_css || "";
}
// Valerie's words in the user's language (`language`): exact text, or patterns with {} for the parts that change.
function tr(text) {
  const S = cfg.strings; if (!S) return text;
  if (S[text] != null) return S[text];
  for (const k in S) {
    if (k.indexOf("{}") < 0) continue;
    const parts = k.split("{}").map((p) => p.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"));
    const m = new RegExp("^" + parts.join("(.*?)") + "$").exec(text);
    if (m) { let out = S[k]; for (const g of m.slice(1)) out = out.replace("{}", g); return out; }
  }
  return text;
}

function toast(msg) {
  const t = document.createElement("div"); t.className = "toast"; t.textContent = tr(msg); ui().appendChild(t);
  enter(t, "page_messages", [{ opacity: 0, transform: "translateX(-50%) translateY(8px)" }, { opacity: 1, transform: "translateX(-50%)" }], 160);
  setTimeout(() => {
    if (anim("page_messages")) return leave(t, "page_messages", [{ opacity: 1, transform: "translateX(-50%)" }, { opacity: 0, transform: "translateX(-50%) translateY(6px)" }], 200);
    t.style.opacity = "0"; setTimeout(() => t.remove(), 250);
  }, toastMs(t.textContent));
}

// Short messages stay toast_seconds, long ones (80+ letters) toast_seconds_long, in between in between.
function toastMs(text) {
  const short = cfg.toast_seconds || 4.8, long = Math.max(short, cfg.toast_seconds_long || short);
  return (short + (long - short) * Math.min(1, Math.max(0, (text.length - 20) / 60))) * 1000;
}

// ---------- scrolling ----------
function scrollable(e) {
  if (!e || e === document.body || e === document.documentElement) return false;
  const s = getComputedStyle(e);
  return /(auto|scroll|overlay)/.test(s.overflowY + s.overflowX) && (e.scrollHeight > e.clientHeight + 4 || e.scrollWidth > e.clientWidth + 4);
}
let innerScroller = null, noInnerUntil = 0;
function scroller() {
  for (let e = document.activeElement; e; e = e.parentElement) if (scrollable(e)) return e;
  const doc = document.scrollingElement || document.documentElement;
  if (doc.scrollHeight > innerHeight + 4) return doc;
  // App-like pages scroll an inner element: pick the largest visible one (scanning is slow, so remember it).
  if (innerScroller && innerScroller.isConnected && scrollable(innerScroller)) return innerScroller;
  // A page with nothing to scroll would otherwise be scanned again on every key press.
  if (performance.now() < noInnerUntil) return doc;
  let best = doc, area = 0;
  for (const e of document.querySelectorAll("div, main, section, article")) {
    if (!scrollable(e)) continue;
    const r = e.getBoundingClientRect(), a = Math.max(0, r.width) * Math.max(0, r.height);
    if (a > area) { area = a; best = e; }
  }
  innerScroller = best === doc ? null : best;
  if (!innerScroller) noInnerUntil = performance.now() + 1500;
  return best;
}
const step = () => cfg.vim.scroll_step || 80;
// Smooth scrolling: each key press adds to a target and the page eases toward it, so holding j glides.
const glide = { el: null, x: 0, y: 0, raf: 0, last: 0 };
function scrollBy(x, y) {
  const el = scroller();
  if (cfg.vim.smooth_scroll === false) return el.scrollBy({ left: x, top: y, behavior: "instant" });
  if (glide.el !== el) { endGlide(); glide.el = el; }
  glide.x += x; glide.y += y;
  if (!glide.raf) {
    // Pages with `scroll-behavior: smooth` would make each step async; we animate, so steps must be instant.
    glide.saved = el.style.scrollBehavior; el.style.scrollBehavior = "auto";
    glide.last = 0; glide.raf = requestAnimationFrame(glideFrame);
  }
}
function endGlide() {
  if (glide.raf) cancelAnimationFrame(glide.raf);
  if (glide.el && glide.saved !== undefined) glide.el.style.scrollBehavior = glide.saved;
  glide.x = glide.y = 0; glide.raf = 0; glide.saved = undefined;
}
function glideFrame(now) {
  // Frame timestamps can predate the key press, so treat the first frame as one normal frame.
  const dt = glide.last ? Math.max(1, Math.min(now - glide.last, 48)) : 16; glide.last = now;
  const f = 1 - Math.pow(0.002, dt / (cfg.vim.scroll_duration_ms || 150));
  const el = glide.el;
  // Whole-pixel steps (at least 1px), finishing exactly on the remaining distance.
  const step = (v) => Math.abs(v) <= 1.5 ? Math.round(v) : Math.round(v * f) || Math.sign(v);
  const dx = step(glide.x), dy = step(glide.y);
  const bx = el.scrollLeft, by = el.scrollTop;
  el.scrollBy({ left: dx, top: dy, behavior: "instant" });
  // Count what actually moved (browsers drop fractions); no movement at all means we hit an edge.
  const mx = el.scrollLeft - bx, my = el.scrollTop - by;
  glide.x = dx && !mx ? 0 : glide.x - mx;
  glide.y = dy && !my ? 0 : glide.y - my;
  if (Math.abs(glide.x) < 0.5 && Math.abs(glide.y) < 0.5) { glide.raf = 0; return endGlide(); }
  glide.raf = requestAnimationFrame(glideFrame);
}
// Holding a scroll key: continuous scrolling that starts gently and speeds up until the key is released.
const hold = { key: null, dx: 0, dy: 0, v: 0, acc: 0, last: 0, raf: 0, el: null };
function startHold(key, dx, dy) {
  if (hold.key) return;
  const el = scroller();
  Object.assign(hold, { key, dx, dy, v: cfg.vim.hold_scroll_speed || 700, acc: 0, last: 0, el });
  hold.saved = el.style.scrollBehavior; el.style.scrollBehavior = "auto";
  hold.raf = requestAnimationFrame(holdFrame);
}
function holdFrame(now) {
  const dt = (hold.last ? Math.max(1, Math.min(now - hold.last, 48)) : 16) / 1000; hold.last = now;
  hold.v = Math.min(cfg.vim.hold_scroll_max_speed || 6000, hold.v + (cfg.vim.hold_scroll_acceleration || 2400) * dt);
  hold.acc += hold.v * dt;
  const px = Math.trunc(hold.acc);
  if (px) {
    const el = hold.el, bx = el.scrollLeft, by = el.scrollTop;
    el.scrollBy({ left: px * hold.dx, top: px * hold.dy, behavior: "instant" });
    hold.acc -= px;
    if (el.scrollLeft === bx && el.scrollTop === by) return stopHold(false); // reached the edge
  }
  hold.raf = requestAnimationFrame(holdFrame);
}
function stopHold(coast = true) {
  if (!hold.key) return;
  cancelAnimationFrame(hold.raf);
  const el = hold.el, carry = coast && cfg.vim.smooth_scroll !== false ? hold.v * 0.06 : 0;
  if (el) el.style.scrollBehavior = hold.saved;
  const { dx, dy } = hold;
  Object.assign(hold, { key: null, raf: 0, el: null });
  // Ease to a stop rather than halting dead.
  if (carry > 1) scrollBy(carry * dx, carry * dy);
}
// On a Russian, Greek or other keyboard a letter key means here what it does on a US one, unless you gave its own letter a job.
function latinKey(e) {
  const k = e.key;
  if (k.length !== 1 || k.charCodeAt(0) < 0x250 || (cfg.vim.bindings || {})[k] != null) return k;
  const m = /^Key([A-Z])$/.exec(e.code);
  return !m ? k : e.shiftKey ? m[1] : m[1].toLowerCase();
}
let holdTimer = 0;
const keysDown = new Set();
addEventListener("keydown", (e) => { if (e.key.length === 1) keysDown.add(latinKey(e).toLowerCase()); }, true);
addEventListener("keyup", (e) => {
  const k = latinKey(e).toLowerCase();
  keysDown.delete(k);
  if (hold.key && k === hold.key) stopHold();
}, true);
addEventListener("blur", () => keysDown.clear());
addEventListener("blur", () => stopHold(false));
document.addEventListener("visibilitychange", () => stopHold(false));

function scrollToEdge(top) {
  const s = scroller();
  endGlide();
  s.scrollTo({ top: top ? 0 : s.scrollHeight, behavior: cfg.vim.smooth_scroll === false ? "instant" : "smooth" });
}

// ---------- link hints ----------
// One pass over every element (including open shadow roots) reading only geometry, so the page lays out once;
// style and hit-test checks then run only for the few hundred candidates actually on screen.
let hints = null;
const CLICK_ROLES = new Set(["button", "link", "tab", "menuitem", "menuitemcheckbox", "menuitemradio", "checkbox", "radio", "switch",
  "option", "treeitem", "combobox", "textbox", "searchbox", "slider", "spinbutton", "gridcell", "row"]);
const FORM_TAGS = new Set(["INPUT", "TEXTAREA", "SELECT"]);
function clickableKind(el) {
  const tag = el.tagName;
  if (el.disabled || el.getAttribute("aria-disabled") === "true") return 0;
  if (tag === "A") return el.hasAttribute("href") || el.hasAttribute("onclick") ? 2 : 0;
  if (tag === "INPUT") return el.type === "hidden" ? 0 : 2;
  if (tag === "BUTTON" || tag === "SELECT" || tag === "TEXTAREA" || tag === "SUMMARY" || tag === "AREA") return 2;
  if (tag === "LABEL") return el.control ? 2 : 0;
  if ((tag === "VIDEO" || tag === "AUDIO") && el.controls) return 2;
  if (el.isContentEditable && !(el.parentElement && el.parentElement.isContentEditable)) return 2;
  const role = el.getAttribute("role");
  if (role && CLICK_ROLES.has(role)) return 2;
  if (el.hasAttribute("onclick") || el.hasAttribute("onmousedown") || el.hasAttribute("jsaction") || el.hasAttribute("aria-haspopup")) return 2;
  const ti = el.getAttribute("tabindex");
  if (ti !== null && +ti >= 0) return 2;
  return 1; // maybe: decided by `cursor: pointer` below
}
function hitsElement(el, r) {
  // Sample a few points: an overlay covering the centre (a play icon on a thumbnail) shouldn't hide the element.
  const root = el.getRootNode && el.getRootNode().elementFromPoint ? el.getRootNode() : document;
  const pts = [[r.left + r.width / 2, r.top + r.height / 2], [r.left + 3, r.top + 3], [r.right - 3, r.bottom - 3], [r.left + r.width / 2, r.top + 3]];
  for (const [x, y] of pts) {
    if (x < 0 || y < 0 || x >= innerWidth || y >= innerHeight) continue;
    const hit = root.elementFromPoint(x, y);
    if (!hit) continue;
    if (hit === el || el.contains(hit) || hit.contains(el)) return true;
    // A shadow host returned from the document: look inside it.
    if (hit.shadowRoot && hit.contains(el.getRootNode().host || el)) return true;
  }
  return false;
}
function collectHintables() {
  const vw = innerWidth, vh = innerHeight, found = [], seen = new Set();
  const onScreen = (r) => r.width >= 3 && r.height >= 3 && r.bottom >= 1 && r.right >= 1 && r.top <= vh - 1 && r.left <= vw - 1;
  // 1. Real controls (links, buttons, inputs, roles…): cheap tag/attribute test first, geometry only for matches.
  const roots = [document];
  for (let i = 0; i < roots.length; i++) {
    for (const el of roots[i].querySelectorAll("*")) {
      if (el.shadowRoot) roots.push(el.shadowRoot);
      if (clickableKind(el) !== 2) continue;
      const r = el.getBoundingClientRect();
      if (onScreen(r)) { found.push({ el, r, kind: 2 }); seen.add(el); }
    }
  }
  // 2. Things that only look clickable (cursor: pointer). Walk the tree but skip whole subtrees that are off-screen,
  //    so huge pages cost about as much as what's visible.
  const walk = (el) => {
    const r = el.getBoundingClientRect();
    const off = r.height > 0 && r.width > 0 && (r.bottom < 0 || r.top > vh || r.right < 0 || r.left > vw);
    if (off && getComputedStyle(el).position === "static") return;
    if (!seen.has(el) && onScreen(r) && clickableKind(el) === 1) found.push({ el, r, kind: 1 });
    for (let c = el.firstElementChild; c; c = c.nextElementSibling) walk(c);
    if (el.shadowRoot) for (let c = el.shadowRoot.firstElementChild; c; c = c.nextElementSibling) walk(c);
  };
  if (document.body) walk(document.body);
  const chosen = new Set(), out = [], styles = new Map();
  const style = (el) => { let s = styles.get(el); if (!s) { s = getComputedStyle(el); styles.set(el, s); } return s; };
  found.sort((a, b) => (a.el.compareDocumentPosition(b.el) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1));
  for (const c of found) {
    const s = style(c.el);
    if (s.visibility !== "visible" || +s.opacity < 0.05 || s.pointerEvents === "none") continue;
    if (c.kind === 1) {
      // The outermost `cursor: pointer` element that isn't a giant wrapper.
      if (s.cursor !== "pointer") continue;
      const p = c.el.parentElement;
      if (p && style(p).cursor === "pointer") continue;
      if (c.r.width * c.r.height > vw * vh * 0.4) continue;
    }
    // One hint per target: skip things nested inside an already-hinted link/button (form fields excepted).
    let dup = false;
    for (let a = c.el.parentElement, n = 0; a && n < 6; a = a.parentElement, n++) {
      if (chosen.has(a) && !FORM_TAGS.has(c.el.tagName)) { dup = true; break; }
    }
    if (dup || !hitsElement(c.el, c.r)) continue;
    chosen.add(c.el);
    out.push(c);
  }
  return out;
}
// vim.ff_keeps_hints: the letters that start hints (f, F) press twice to keep them on, so they aren't label letters.
const ffKeeps = () => cfg.vim.ff_keeps_hints !== false && cfg.vim.hint_mode !== "stay";
const hintStarters = () => new Set(Object.entries(cfg.vim.bindings || {}).filter(([k, v]) => k.length === 1 && (v === "hints" || v === "hints_new_tab")).map(([k]) => k.toLowerCase()));
// vim.hints_use_scroll_keys: false keeps the scroll keys (j k h l) out of hint labels so they scroll while hints show.
const SCROLLS = new Set(["scroll_down", "scroll_up", "scroll_left", "scroll_right"]);
const scrollKeys = () => cfg.vim.hints_use_scroll_keys ? new Set() : new Set(Object.entries(cfg.vim.bindings || {}).filter(([k, v]) => k.length === 1 && SCROLLS.has(v)).map(([k]) => k.toLowerCase()));
const hintChars = () => {
  const all = [...new Set((cfg.vim.hint_characters || "sadfjklewcmpgh").toLowerCase())].join("");
  const skip = scrollKeys();
  if (ffKeeps()) for (const k of hintStarters()) skip.add(k);
  const rest = [...all].filter((c) => !skip.has(c)).join("");
  return rest.length >= 2 ? rest : all;
};
function labels(n, chars = hintChars()) {
  let out = [""];
  while (out.length < n || (out.length === 1 && out[0] === "")) {
    const prefix = out.shift();
    for (const c of chars) out.push(prefix + c);
  }
  return out.slice(0, n);
}
// What a control is, not where it sits: its text, link and names.
function controlKey(el) {
  const a = (n) => el.getAttribute(n) || "";
  let href = "";
  if (typeof el.href === "string" && el.href) {
    try { const u = new URL(el.href); href = (u.origin === location.origin ? "" : u.host) + u.pathname; } catch (_) {}
  }
  const text = (FORM_TAGS.has(el.tagName) ? "" : el.textContent || "").replace(/\s+/g, " ").trim().slice(0, 80);
  // Numbers are dropped (counts, ids in links), so "Commits" is the same keys on every merge request.
  return [el.tagName, a("role"), a("type"), a("name"), /\d/.test(el.id) ? "" : el.id, a("data-testid") || a("data-qa-selector"),
    href, a("aria-label"), a("title"), a("placeholder"), text].join("|").replace(/\d+/g, "#");
}
function fnv1a(s) { let h = 0x811c9dc5; for (let i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 0x01000193); } return h >>> 0; }
const hintId = (key) => fnv1a(key).toString(36);
// What a button says, for matching pins: counts like "Commits 4" or "Approve (2)" left out.
const said = (t) => (t || "").replace(/[([]?\d+[)\]]?/g, "").replace(/\s+/g, " ").trim().toLowerCase();
// Labels hashed from each control's key, so a button keeps its letters across visits and pages. Pinned labels
// (sites.<host>.hints) and ones used before on this site (vim.remember_hints) come first and stay reserved even when
// their button isn't on the page, so a remembered key never clicks something else.
function stableLabels(items) {
  const chars = hintChars(), n = chars.length, out = new Array(items.length);
  if (n < 2) return labels(items.length);
  const ok = (l) => l && [...l].every((c) => chars.includes(c));
  const reserved = new Set(), within = new Set();
  const free = (l) => { if (reserved.has(l) || within.has(l)) return false; for (let k = 1; k < l.length; k++) if (reserved.has(l.slice(0, k))) return false; return true; };
  const reserve = (l) => { reserved.add(l); for (let k = 1; k < l.length; k++) within.add(l.slice(0, k)); };
  const claim = (list, fits) => list.filter(([k, l]) => k && fits(l) && free(l) && (reserve(l), true));
  // Pins may use any letter or digit; one outside hint_characters can't clash with anything.
  const pins = claim(Object.entries(cfg.hint_pins || {}).map(([name, l]) => [said(name), String(l).toLowerCase()]), (l) => /^[a-z0-9]{1,4}$/.test(l));
  const known = claim(Object.entries(cfg.hint_memory || {}), ok);
  const byId = new Map(known), given = new Set();
  for (const [name, l] of pins) {
    const i = items.findIndex((it, j) => !out[j] && [it.el.getAttribute("aria-label"), it.el.getAttribute("title"), it.el.getAttribute("placeholder"), it.el.textContent].some((t) => said(t) === name));
    if (i >= 0) { out[i] = l; given.add(l); }
  }
  items.forEach((it, i) => { const l = byId.get(it.id); if (!out[i] && l && !given.has(l)) { out[i] = l; given.add(l); } });
  // Everything else: same-length labels from the free ones; a button whose own label is taken moves to the next free one.
  const rest = items.map((it, i) => ({ i, k: it.key, h: fnv1a(it.key) })).filter((x) => !out[x.i]);
  let len = 2, slots = [];
  for (;; len++) {
    slots = [];
    for (let s = 0; s < n ** len; s++) { let l = ""; for (let j = 0, v = s; j < len; j++, v = Math.floor(v / n)) l = chars[v % n] + l; slots.push(free(l) ? l : null); }
    if (slots.filter(Boolean).length * 0.6 >= rest.length || len >= 4) break;
  }
  rest.sort((a, b) => a.h - b.h || (a.k < b.k ? -1 : a.k > b.k ? 1 : 0));
  const taken = new Set(), losers = [];
  for (const x of rest) { const s = x.h % slots.length; if (slots[s] && !taken.has(s)) { taken.add(s); out[x.i] = slots[s]; } else losers.push(x); }
  for (const x of losers) {
    let s = x.h % slots.length, tries = 0;
    while ((!slots[s] || taken.has(s)) && tries++ < slots.length) s = (s + 1) % slots.length;
    if (tries > slots.length) continue;
    taken.add(s); out[x.i] = slots[s];
  }
  return out;
}
// vim.hint_mode: stay keeps hints coming back (after each click, on each new page, after scrolling) until Escape.
let hintStay = null, stayTimer = 0, idleTimer = 0;
function stayOff() { clearTimeout(stayTimer); clearTimeout(idleTimer); if (hintStay) { hintStay = null; post({ t: "hint_stay", on: false }); } }
function hintsAgain(ms) {
  clearTimeout(stayTimer);
  stayTimer = setTimeout(() => {
    if (!hintStay || mode === "copy" || mode === "insert" || editable(deepActive())) return;
    if (mode === "hints") { if (hints.typed) return; stopHints(); }
    startHints(hintStay.newTab, true);
  }, ms);
}
// vim.hint_timeout: hints that stay on go after this many seconds without a click (idle = ms already gone).
function stayAwake(idle) {
  clearTimeout(idleTimer);
  const ms = (+cfg.vim.hint_timeout || 0) * 1000;
  if (!hintStay || !ms) return true;
  if (idle >= ms) { stayOff(); return false; }
  idleTimer = setTimeout(() => { stayOff(); if (mode === "hints") stopHints(); }, ms - idle);
  return true;
}
// A hint was just used (f or a pick): Valerie notes the time so the next page knows how long hints have sat idle.
function stayUsed() { if (!hintStay) return; post({ t: "hint_stay", on: true, new_tab: hintStay.newTab }); stayAwake(0); }
// Valerie says hints were on when the last page in this tab was left, idle ms ago.
function keepHints(newTab, idle) { if (!cfg.vim.enabled || excluded()) return; hintStay = { newTab: !!newTab }; if (stayAwake(+idle || 0)) hintsAgain(0); }
addEventListener("scroll", () => {
  if (!hintStay) return;
  if (mode === "hints" && !hints.typed) stopHints();
  hintsAgain(180);
}, { capture: true, passive: true });
if (document.readyState === "loading") addEventListener("DOMContentLoaded", () => post({ t: "hint_stay_ask" }), { once: true });
else post({ t: "hint_stay_ask" });
// What's clickable on screen, each with its label, in reading order.
function labeledHintables() {
  let items = collectHintables();
  if (cfg.vim.hint_labels !== "reading_order") {
    // Repeats ("Reply" on every comment) are told apart by their order on the page.
    const seen = new Map();
    for (const it of items) { const k = controlKey(it.el), c = seen.get(k) || 0; seen.set(k, c + 1); it.key = k + "#" + c; it.id = hintId(it.key); }
    const ls = stableLabels(items);
    items.forEach((it, i) => { it.label = ls[i]; });
    items = items.filter((it) => it.label);
  }
  // Reading order: top to bottom, then left to right, so nearby things get similar labels.
  items.sort((a, b) => Math.round(a.r.top / 8) - Math.round(b.r.top / 8) || a.r.left - b.r.left);
  if (cfg.vim.hint_labels === "reading_order") { const ls = labels(items.length); items.forEach((it, i) => { it.label = ls[i]; }); }
  return items;
}
// Hints worked out ahead while ff is on in another tab (vim.ff_prepare_tabs), so they show at once when you come here.
// Any change to the page, a scroll or a resize throws them away.
let prepped = null, prepWatch = null;
function dropPrepped() { prepped = null; if (prepWatch) { prepWatch.disconnect(); prepWatch = null; } }
function prepHints() {
  if (!cfg.vim.enabled || excluded() || mode === "hints" || prepped || !document.body) return;
  const items = labeledHintables();
  prepped = { items, x: scrollX, y: scrollY, w: innerWidth, h: innerHeight };
  prepWatch = new MutationObserver(dropPrepped);
  prepWatch.observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
}
function takePrepped() {
  const p = prepped; dropPrepped();
  if (!p || p.x !== scrollX || p.y !== scrollY || p.w !== innerWidth || p.h !== innerHeight || !p.items.every((it) => it.el.isConnected)) return null;
  return p.items;
}
addEventListener("scroll", () => { if (prepped) dropPrepped(); }, { capture: true, passive: true });
// ff moved to another tab with you (vim.ff_follows_tabs): it ends here.
// Valerie already knows, so nothing is sent back (a late "off" could undo a quick switch back here).
function endHints() { clearTimeout(stayTimer); clearTimeout(idleTimer); hintStay = null; if (mode === "hints") stopHints(); }
function startHints(newTab, quiet) {
  const t0 = performance.now();
  if (cfg.vim.hint_mode === "stay" && (!quiet || !hintStay)) { hintStay = { newTab: !!newTab }; stayUsed(); }
  const items = takePrepped() || labeledHintables();
  if (!items.length) return quiet ? undefined : toast("Nothing to click");
  const root = ui(), frag = document.createDocumentFragment();
  hints = { newTab, typed: "", items: items.map(({ el, r, id, label }) => {
    const d = document.createElement("div"); d.className = "hint"; d.textContent = label;
    d.style.transform = `translate(${Math.max(r.left - 2, 0)}px, ${Math.max(r.top - 2, 0)}px)`;
    frag.appendChild(d);
    return { e: el, label, d, id };
  }), ms: performance.now() - t0 };
  root.appendChild(frag);
  mode = "hints";
  if (!quiet && hintStay && ffKeeps()) hints.f = true; // f pressed while hints stay counts as the first f of ff
  if (!quiet && !hintStay && ffKeeps() && !ffTipAsked) { ffTipAsked = true; post({ t: "hint_ff_tip" }); }
}
function stopHints() { if (hints) for (const h of hints.items) h.d.remove(); hints = null; mode = "normal"; }
let ffTipAsked = false;
function hintKey(k) {
  if (k === "Escape") { stayOff(); return stopHints(); }
  // f again before any label letter: hints stay on after each click (vim.ff_keeps_hints); ff while they stay ends them, like Escape.
  if (!hints.typed && ffKeeps() && k.length === 1 && hintStarters().has(k.toLowerCase()) && !hintChars().includes(k.toLowerCase())) {
    if (!hintStay) { hintStay = { newTab: hints.newTab }; stayUsed(); }
    else if (hints.f) { stayOff(); stopHints(); }
    else hints.f = true;
    return;
  }
  // A scroll key before any label letter scrolls; hints that stay come back after (the scroll listener), others end.
  if (!hints.typed && k.length === 1 && scrollKeys().has(k) && !hintChars().includes(k)) {
    const action = cfg.vim.bindings[k];
    if (!hintStay) stopHints();
    return run(action);
  }
  hints.f = false;
  if (k === "Backspace") hints.typed = hints.typed.slice(0, -1);
  else if (k.length === 1) hints.typed += k.toLowerCase();
  else return;
  const typed = hints.typed;
  let left = 0, last = null;
  for (const h of hints.items) {
    const on = h.label.startsWith(typed);
    if (on) { left++; last = h; }
    if (on !== !h.hidden) { h.hidden = !on; h.d.style.display = on ? "" : "none"; }
    if (on) {
      // DOM building, not innerHTML: sites with Trusted Types (YouTube, Google) reject innerHTML.
      const t = document.createElement("span"); t.className = "typed"; t.textContent = typed;
      h.d.replaceChildren(t, h.label.slice(typed.length));
    }
  }
  if (left === 1 && last.label === typed) {
    const nt = hints.newTab; stopHints();
    rememberHint(last); stayUsed();
    const r = anim("keyboard_click") && last.e.getBoundingClientRect();
    activate(last.e, nt); if (r) clickRing(r);
    // A text box or menu picked means typing comes next, so hints end there.
    if (hintStay) { const a = deepActive(); if (a && (editable(a) || a.tagName === "SELECT")) stayOff(); else hintsAgain(500); }
  }
  else if (!left && hintStay) { hints.typed = ""; hintKey("Backspace"); }
  else if (!left) stopHints();
}
// The label you just used stays with that button on this site (vim.remember_hints), unless it's pinned already.
function rememberHint(h) {
  if (!h.id || !cfg.vim.remember_hints || Object.values(cfg.hint_pins || {}).some((l) => String(l).toLowerCase() === h.label)) return;
  const mem = cfg.hint_memory || (cfg.hint_memory = {});
  if (mem[h.id] === h.label) return;
  for (const k of Object.keys(mem)) if (mem[k] === h.label) delete mem[k];
  mem[h.id] = h.label;
  post({ t: "hint_used", id: h.id, label: h.label });
}
// A ring that grows off what a hint clicked and fades; drawn after the click so it never holds it up.
let ring = null;
function clickRing(r) {
  if (ring) ring.remove();
  const el = ring = document.createElement("div"); el.className = "ring";
  Object.assign(el.style, { left: r.left + "px", top: r.top + "px", width: r.width + "px", height: r.height + "px" });
  ui().appendChild(el);
  const gone = () => { el.remove(); if (ring === el) ring = null; };
  el.animate([{ opacity: 0.8, transform: "none" }, { opacity: 0, transform: `scale(${(r.width + 12) / r.width}, ${(r.height + 12) / r.height})` }],
    { duration: 320, easing: EASE, fill: "forwards" }).onfinish = gone;
  setTimeout(gone, 370);
}
// ---------- copy mode (c): letters pick what to copy, zooming from parts of the page to lines, words and parts of words ----------
// a copies all of what's picked, Shift on a letter starts a range that the next letter ends, Backspace goes back up.
let cp = null;
const COPY_COLORS = ["#8aa4ff", "#ff9a76", "#5fd6a8", "#ea8be0", "#ffd166", "#6fd3ee"];
const copyChars = () => hintChars().replace(/a/g, "") || "sdfjkl";
const SKIP_TAGS = new Set(["SCRIPT", "STYLE", "NOSCRIPT", "TEMPLATE", "svg", "IMG", "VIDEO", "AUDIO", "CANVAS", "IFRAME", "VALERIE-UI", "SELECT", "OPTION"]);
const UNIT_TAGS = /^(TABLE|TBODY|PRE|UL|OL|DL|BLOCKQUOTE|FIGURE)$/;
// Line-number cells of diff and code views: left out of what's copied.
const NUMBERED = "[data-line-number],[data-linenumber],[class*='line-num'],[class*='blob-num'],[class*='linenumber'],[class*='lineNumber'],[class*='line-number']";
const onView = (r) => r.width >= 2 && r.height >= 2 && r.bottom > 0 && r.right > 0 && r.top < innerHeight && r.left < innerWidth;
const visArea = (r) => Math.max(0, Math.min(r.right, innerWidth) - Math.max(r.left, 0)) * Math.max(0, Math.min(r.bottom, innerHeight) - Math.max(r.top, 0));
const short = (t) => { t = t.replace(/\s+/g, " ").trim(); return t.length > 28 ? t.slice(0, 27) + "…" : t; };
const copyable = (el) => el.tagName === "TEXTAREA" || el.tagName === "INPUT" && !/^(hidden|password|button|submit|reset|checkbox|radio|file|image|range|color)$/i.test(el.type);
function hasText(el) {
  if (FORM_TAGS.has(el.tagName)) return copyable(el) && /\S/.test(el.value);
  if (el.shadowRoot && /\S/.test(el.shadowRoot.textContent)) return true;
  // Small things check what shows: an icon button's hidden tooltip isn't text.
  const t = el.textContent;
  return /\S/.test(t) && (t.length > 400 || /\S/.test(el.innerText));
}
// Text right inside el that shows (screen-reader-only text is clipped to nothing).
function directText(el) {
  for (let n = el.firstChild; n; n = n.nextSibling) {
    if (n.nodeType !== 3 || !/\S/.test(n.data)) continue;
    const r = document.createRange(); r.selectNodeContents(n);
    const b = r.getBoundingClientRect(); if (b.width > 2 && b.height > 2) return true;
  }
  return false;
}
// An inline wrapper around blocks (custom elements are inline unless styled) lays out like a block.
function holdsBlocks(el) {
  let n = 0;
  for (let c = el.firstElementChild; c && n < 30; c = c.nextElementSibling, n++) if (!/^(inline|none|contents|ruby)/.test(getComputedStyle(c).display) || /^inline-(block|flex|grid|table)/.test(getComputedStyle(c).display) && c.getBoundingClientRect().width > innerWidth / 3) return true;
  return false;
}
// form.children is the form's field named "children" when it has one, so ask Element itself.
const childrenOf = Object.getOwnPropertyDescriptor(Element.prototype, "children").get;
const kidsOf = (n) => (n.nodeType === 1 ? childrenOf.call(n) : n.children);
// What inside el shows text on screen, each with its box.
function textKids(el) {
  const out = [];
  const add = (list) => {
    for (const c of list) {
      if (SKIP_TAGS.has(c.tagName)) continue;
      if (c.tagName === "SLOT") { add(c.assignedElements({ flatten: true })); continue; }
      const r = c.getBoundingClientRect();
      if (!r.width && !r.height) { if (getComputedStyle(c).display === "contents") add(kidsOf(c.shadowRoot || c)); continue; }
      if (!onView(r) || !hasText(c)) continue;
      const s = getComputedStyle(c);
      if (s.visibility === "hidden" || +s.opacity < 0.05) continue;
      out.push({ el: c, r, inline: /^(inline|ruby)/.test(s.display) && !/^inline-/.test(s.display) && !holdsBlocks(c) });
    }
  };
  add(kidsOf(el.shadowRoot || el));
  // A diff row's narrow line-number and +/- cells aren't stops.
  if (out.length > 1) { const real = out.filter((k) => k.r.width > 64 || !/^[\s\d+\-]*$/.test(k.el.textContent)); if (real.length) return real; }
  return out;
}
// el's pieces worth a stop, past wrappers that hold only one; { atom } when it's a run of text, for lines and words.
function split(el) {
  const chain = [el];
  for (let i = 0; i < 60; i++) {
    if (FORM_TAGS.has(el.tagName)) break;
    const kids = textKids(el), blocks = kids.filter((k) => !k.inline).length;
    if (!blocks || blocks < 2 && directText(el)) break;
    if (kids.length > 1) return { kids, chain };
    el = kids[0].el; chain.push(el);
  }
  return { atom: el, chain };
}
// Tables, code, lists and runs of alike rows stay whole on the first screen; their letter opens them.
function isUnit(s) {
  if (s.chain.some((e) => UNIT_TAGS.test(e.tagName))) return true;
  const key = (e) => e.tagName + "." + (typeof e.className === "string" ? e.className.trim().split(/\s+/)[0] : "");
  // The files of a diff, a run of code samples.
  if (s.kids.every((k) => key(k.el) === key(s.kids[0].el) && k.el.querySelector("table, pre"))) return true;
  if (s.kids.length < 6) return false;
  const n = new Map(); let most = 0, top = "";
  for (const { el } of s.kids) { const v = (n.get(key(el)) || 0) + 1; n.set(key(el), v); if (v > most) { most = v; top = key(el); } }
  return most >= s.kids.length * 0.75 && !/^(P|H\d)\./.test(top);
}
// Splits the biggest piece on screen again and again, up to a count; the first screen only splits big pieces.
function partition(root, top) {
  const first = split(root);
  if (first.atom) return first;
  const zones = first.kids.map((k) => ({ el: k.el, r: k.r })), done = new Set();
  const max = top ? Math.max(4, cfg.vim.copy_zones || 20) : 120, least = top ? innerWidth * innerHeight * 0.12 : -1;
  for (let n = 0; n < 500; n++) {
    let best = -1, size = least;
    zones.forEach((z, i) => { const a = visArea(z.r); if (!done.has(z.el) && a > size) { best = i; size = a; } });
    if (best < 0) break;
    const z = zones[best]; done.add(z.el);
    const s = split(z.el);
    if (s.atom || top && isUnit(s) || zones.length - 1 + s.kids.length > max) continue;
    zones.splice(best, 1, ...s.kids.map((k) => ({ el: k.el, r: k.r })));
  }
  return { zones };
}
// The text of a run of inline content, with where each piece came from, so a slice of it becomes a Range.
function textIndex(el) {
  const parts = [], keeps = new Map();
  let s = "";
  const ws = (p) => { let v = keeps.get(p); if (v === undefined) keeps.set(p, v = getComputedStyle(p).whiteSpace); return v; };
  const walk = (n) => {
    for (let c = n.firstChild; c; c = c.nextSibling) {
      if (c.nodeType === 3) {
        if (!c.data) continue;
        const d = /^(pre|break)/.test(ws(c.parentElement || el)) ? c.data : c.data.replace(/[\n\r\t]/g, " ");
        parts.push({ node: c, at: s.length, len: d.length }); s += d;
      } else if (c.nodeType === 1 && !SKIP_TAGS.has(c.tagName)) {
        if (c.tagName === "BR") { parts.push({ node: c, at: s.length, len: 1, br: true }); s += "\n"; }
        else if (c.getClientRects().length || getComputedStyle(c).display === "contents") walk(c.shadowRoot || c);
      }
    }
  };
  walk(el.shadowRoot || el);
  return { s, parts, code: ws(el) === "pre" || /mono|courier|consol|menlo/i.test(getComputedStyle(el).fontFamily) };
}
function locate(ix, o, end) {
  const p = ix.parts; let lo = 0, hi = p.length - 1;
  while (lo < hi) { const m = (lo + hi + 1) >> 1; if (end ? p[m].at < o : p[m].at <= o) lo = m; else hi = m - 1; }
  return p[lo];
}
function rangeOf(ix, a, b) {
  const r = document.createRange(), s = locate(ix, a, false), e = locate(ix, b, true);
  if (s.br) r.setStartAfter(s.node); else r.setStart(s.node, Math.min(a - s.at, s.len));
  if (e.br) r.setEndBefore(e.node); else r.setEnd(e.node, Math.max(0, Math.min(b - e.at, e.len)));
  return r;
}
const TEXT_KINDS = ["lines", "sentences", "words", "parts"];
// Spans [a, b) of the text one step finer than `after`: lines, sentences (not in code), words, parts of a word.
function textSplit(ix, a, b, after) {
  const t = ix.s.slice(a, b);
  for (const kind of TEXT_KINDS.slice(TEXT_KINDS.indexOf(after) + 1)) {
    if (kind === "sentences" && (ix.code || typeof Intl === "undefined" || !Intl.Segmenter)) continue;
    const out = [];
    const push = (at, piece) => { const lead = piece.length - piece.trimStart().length, body = piece.trim(); if (body) out.push({ a: a + at + lead, b: a + at + lead + body.length }); };
    if (kind === "lines") { let at = 0; for (const line of t.split("\n")) { push(at, line); at += line.length + 1; } }
    else if (kind === "sentences") { for (const x of new Intl.Segmenter(undefined, { granularity: "sentence" }).segment(t)) push(x.index, x.segment); }
    else if (kind === "words") { for (const m of t.matchAll(/\S+/g)) push(m.index, m[0]); }
    else for (const m of t.matchAll(/[\p{L}\p{N}_]+(?:['’][\p{L}\p{N}_]+)*/gu)) push(m.index, m[0]);
    if (out.length > 1) return { kind, spans: out };
  }
  return null;
}
function textLevel(ix, a, b, after) {
  if (!ix.parts.length) return null;
  const t = textSplit(ix, a, b, after);
  return t && { ix, a, b, kind: t.kind, spans: t.spans, name: short(ix.s.slice(a, b)) };
}
// Lines lose the indentation they all share, and blank lines at either end.
function dedent(t) {
  const lines = t.split("\n").map((l) => l.trimEnd());
  while (lines.length && !lines[0]) lines.shift();
  while (lines.length && !lines[lines.length - 1]) lines.pop();
  const indent = Math.min(...lines.filter(Boolean).map((l) => l.length - l.trimStart().length));
  return lines.map((l) => l.slice(indent)).join("\n");
}
// Code keeps its indentation (less what all its lines share); prose has its spaces tidied.
function spanText(ix, a, b) {
  const t = ix.s.slice(a, b);
  if (!ix.code) return t.split("\n").map((l) => l.replace(/\s+/g, " ").trim()).filter(Boolean).join("\n");
  return t.includes("\n") ? dedent(ix.s.slice(ix.s.lastIndexOf("\n", a - 1) + 1, b)) : t.trim();
}
const trimEdges = (w) => w.replace(/^["'“”‘’()[\]{}<>.,;:!?]+|["'“”‘’()[\]{}<>.,;:!?]+$/g, "") || w;
// el's text as it shows, like innerText but without screen-reader-only text, line numbers and other bits the site
// won't let you select; only what's inside `within` when given.
function visibleText(el, within) {
  if (FORM_TAGS.has(el.tagName)) return el.value || "";
  if (!within && el.getElementsByTagName("*").length > 30000) return dedent(el.innerText || "");
  let out = "";
  const ends = () => { out = out.replace(/ +$/, ""); if (out && !out.endsWith("\n")) out += "\n"; };
  const walk = (n, pre) => {
    for (let c = (n.shadowRoot || n).firstChild; c; c = c.nextSibling) {
      if (within && !within.intersectsNode(c)) continue;
      if (c.nodeType === 3) {
        let d = pre ? c.data : c.data.replace(/\s+/g, " ");
        if (!pre && (!out || /[\s]$/.test(out))) d = d.replace(/^ /, "");
        out += d; continue;
      }
      if (c.nodeType !== 1 || SKIP_TAGS.has(c.tagName) || FORM_TAGS.has(c.tagName)) continue;
      if (c.tagName === "BR") { out += "\n"; continue; }
      const st = getComputedStyle(c), shown = st.display;
      if (shown === "none" || st.visibility === "hidden" || st.userSelect === "none" || c.matches(NUMBERED)) continue;
      if (shown !== "contents") { const r = c.getBoundingClientRect(); if ((r.width <= 1 || r.height <= 1) && st.overflow !== "visible") continue; }
      const cell = shown === "table-cell", block = !cell && !/^(inline|contents|ruby)/.test(shown);
      if (block) ends();
      walk(c, /^(pre|break)/.test(st.whiteSpace));
      if (cell) out += "\t"; else if (block) ends();
    }
  };
  walk(el, /^(pre|break)/.test(getComputedStyle(el).whiteSpace));
  out = dedent(out.replace(/\t+$/gm, "")).replace(/\n{3,}/g, "\n\n");
  // Some sites make whole areas unselectable; their text is still what was asked for.
  return out || within ? out : dedent(el.innerText || "");
}
// A level is a part of the page split into pieces: { el } splits into parts of the page, { ix, spans } into pieces of text.
function elLevel(el) {
  if (FORM_TAGS.has(el.tagName)) return null;
  const p = partition(el, false);
  if (p.zones) return { el, name: short(el.getAttribute("aria-label") || el.innerText.slice(0, 200)) };
  return textLevel(textIndex(p.atom), 0, Infinity);
}
// Boxes for a range's lines: one per line rather than one per highlighted word of code.
function lineBoxes(rects) {
  const out = [];
  for (const r of rects) {
    if (!onView(r)) continue;
    const o = out.find((x) => Math.min(x.bottom, r.bottom) - Math.max(x.top, r.top) > Math.min(x.height, r.height) / 2);
    if (o) { o.left = Math.min(o.left, r.left); o.right = Math.max(o.right, r.right); o.top = Math.min(o.top, r.top); o.bottom = Math.max(o.bottom, r.bottom); o.height = o.bottom - o.top; }
    else out.push({ left: r.left, right: r.right, top: r.top, bottom: r.bottom, height: r.height });
  }
  return out.slice(0, 12);
}
// A box around what's in el rather than el itself: a paragraph beside a floated picture is as wide as the page.
function tight(el, r) {
  if (FORM_TAGS.has(el.tagName)) return r;
  const g = document.createRange(); g.selectNodeContents(el);
  const t = g.getBoundingClientRect();
  if (t.width < 2 || t.height < 2) return r;
  const left = Math.max(r.left, t.left), top = Math.max(r.top, t.top), right = Math.min(r.right, t.right), bottom = Math.min(r.bottom, t.bottom);
  return right - left >= 2 && bottom - top >= 2 ? { left, top, right, bottom, width: right - left, height: bottom - top } : r;
}
function zonesOf(lv) {
  if (lv.spans) {
    const out = [];
    for (const sp of lv.spans) { const rects = lineBoxes(rangeOf(lv.ix, sp.a, sp.b).getClientRects()); if (rects.length) out.push({ a: sp.a, b: sp.b, rects }); }
    return out;
  }
  const p = partition(lv.el, lv.top);
  return (p.zones || []).map((z) => ({ el: z.el, rects: [tight(z.el, z.r)] }))
    .sort((x, y) => Math.round(x.rects[0].top / 8) - Math.round(y.rects[0].top / 8) || x.rects[0].left - y.rects[0].left);
}
function zoneText(lv, z) {
  if (z.el) return visibleText(z.el);
  const t = spanText(lv.ix, z.a, z.b);
  return lv.kind === "words" ? trimEdges(t) : t;
}
function startCopy() {
  if (!document.body) return toast("Nothing to copy");
  const p = partition(document.body, true);
  const lv = p.zones ? { el: document.body, top: true } : textLevel(textIndex(p.atom), 0, Infinity);
  if (!lv) return toast("Nothing to copy");
  lv.top = true;
  cp = { stack: [lv], typed: "", from: null, shift: false, boxes: [], zones: [], pill: null, timer: 0 };
  mode = "copy";
  addEventListener("scroll", copyMoved, true); addEventListener("resize", copyMoved);
  drawCopy();
}
function stopCopy() {
  if (!cp) return;
  for (const b of cp.boxes) b.remove();
  if (cp.pill) cp.pill.remove();
  removeEventListener("scroll", copyMoved, true); removeEventListener("resize", copyMoved);
  clearTimeout(cp.timer); cp = null; mode = "normal";
}
// The page moved under the boxes: hide them, and draw them again where things are once it settles.
function copyMoved(e) {
  if (!cp || e && inOurUi(e)) return;
  for (const b of cp.boxes) b.style.display = "none";
  clearTimeout(cp.timer); cp.timer = setTimeout(() => { if (cp) { cp.typed = ""; drawCopy(); } }, 120);
}
addEventListener("mousedown", (e) => { if (cp && e.isTrusted && !inOurUi(e)) stopCopy(); }, true);
function drawCopy() {
  for (const b of cp.boxes) b.remove();
  cp.boxes = [];
  const lv = cp.stack[cp.stack.length - 1], zones = zonesOf(lv), ls = labels(zones.length, copyChars()), frag = document.createDocumentFragment();
  zones.forEach((z, i) => {
    const c = COPY_COLORS[i % COPY_COLORS.length], f = cp.from, from = f && (f.el ? f.el === z.el : f.a === z.a && f.b === z.b);
    z.label = ls[i]; z.parts = [];
    for (const r of z.rects) {
      const b = document.createElement("div"); b.className = from ? "cz from" : "cz"; b.style.setProperty("--c", c);
      const l = Math.max(r.left, 0), t = Math.max(r.top, 0);
      Object.assign(b.style, { left: l - 1 + "px", top: t - 1 + "px", width: Math.min(r.right, innerWidth) - l + 2 + "px", height: Math.min(r.bottom, innerHeight) - t + 2 + "px" });
      z.parts.push(b);
    }
    // Letters stay off the text: text pieces get theirs just above, parts of the page in the margin to their left.
    const r = z.rects[0], d = document.createElement("div"); d.className = "hint cl"; d.style.background = c; d.textContent = z.label;
    const above = lv.spans && r.top >= 16, margin = !lv.spans && r.left >= 30;
    d.style.transform = `translate(${margin ? `calc(${r.left - 3}px - 100%)` : Math.max(lv.spans ? r.left - 2 : r.left + 2, 0) + "px"}, ${Math.max(above ? r.top - 16 : r.top + 2, 0)}px)`;
    z.d = d; z.parts.push(d);
    for (const p of z.parts) { frag.appendChild(p); cp.boxes.push(p); }
  });
  cp.zones = zones;
  if (!cp.pill) { cp.pill = document.createElement("div"); cp.pill.className = "pill"; frag.appendChild(cp.pill); }
  const what = { lines: "lines", sentences: "sentences", words: "words", parts: "pieces" }[lv.kind] || "parts";
  cp.pill.textContent = (cp.stack.length > 1 ? `Copy · ${what} of “${lv.name}”` : "Copy") + (cp.from ? ` · from “${short(zoneText(lv, cp.from))}”` : "")
    + (zones.length ? "" : " · nothing here on screen") + (cfg.escape_hints ? " · a: all · Shift+letter: range · Backspace: back · esc: leave" : "");
  ui().appendChild(frag);
}
function copyDone(text, rects) {
  stopCopy();
  text = dedent(text || "");
  if (!text) return toast("Nothing to copy");
  const one = text.replace(/\s+/g, " "), lines = text.split("\n").length;
  copyText(text, lines > 1 ? `Copied ${lines} lines` : `Copied “${one.length > 48 ? one.slice(0, 47) + "…" : one}”`);
  const rs = (rects || []).filter(onView);
  if (rs.length && anim("keyboard_click")) {
    const l = Math.max(0, Math.min(...rs.map((r) => r.left))), t = Math.max(0, Math.min(...rs.map((r) => r.top)));
    const w = Math.min(innerWidth, Math.max(...rs.map((r) => r.right))) - l, h = Math.min(innerHeight, Math.max(...rs.map((r) => r.bottom))) - t;
    if (w > 0 && h > 0) clickRing({ left: l, top: t, width: w, height: h });
  }
}
function copyAll() {
  const lv = cp.stack[cp.stack.length - 1];
  if (lv.spans) return copyDone(spanText(lv.ix, lv.a, Math.min(lv.b, lv.ix.s.length)));
  copyDone(visibleText(lv.el), lv.el === document.body ? [] : [lv.el.getBoundingClientRect()]);
}
function copyRange(lv, f, z) {
  const rects = [...f.rects, ...z.rects];
  if (!f.el) return copyDone(spanText(lv.ix, Math.min(f.a, z.a), Math.max(f.b, z.b)), rects);
  const [x, y] = f.el.compareDocumentPosition(z.el) & Node.DOCUMENT_POSITION_PRECEDING ? [z.el, f.el] : [f.el, z.el];
  let t = "";
  try {
    const r = document.createRange(); r.setStartBefore(x); r.setEndAfter(y);
    const c = r.commonAncestorContainer;
    if (!r.collapsed) t = visibleText(c.nodeType === 1 ? c : c.parentElement, r);
  } catch (_) {}
  copyDone(t || (x === y ? visibleText(x) : visibleText(x) + "\n" + visibleText(y)), rects);
}
function copyPick(z, shift) {
  const lv = cp.stack[cp.stack.length - 1];
  if (cp.from) return copyRange(lv, cp.from, z);
  if (shift) { cp.from = z; return drawCopy(); }
  const next = z.el ? elLevel(z.el) : textLevel(lv.ix, z.a, z.b, lv.kind);
  if (!next) return copyDone(zoneText(lv, z), z.rects);
  cp.stack.push(next); cp.from = null; drawCopy();
}
function copyKey(e) {
  const k = latinKey(e);
  if (k === "Escape") return stopCopy();
  if (k === "Backspace") {
    if (cp.typed) cp.typed = cp.typed.slice(0, -1);
    else if (cp.from) cp.from = null;
    else if (cp.stack.length > 1) cp.stack.pop();
    else return stopCopy();
    return drawCopy();
  }
  if (e.repeat) return;
  if (k === "Enter" || !cp.typed && (k === "a" || k === "A")) return copyAll();
  if (k.length !== 1) return;
  if (!cp.typed) cp.shift = e.shiftKey;
  cp.typed += k.toLowerCase();
  const hits = cp.zones.filter((z) => z.label.startsWith(cp.typed));
  if (!hits.length) cp.typed = "";
  else if (hits.length === 1 && hits[0].label === cp.typed) { cp.typed = ""; return copyPick(hits[0], cp.shift); }
  for (const z of cp.zones) {
    const on = z.label.startsWith(cp.typed);
    for (const p of z.parts) p.style.display = on ? "" : "none";
    const t = document.createElement("span"); t.className = "typed"; t.textContent = cp.typed;
    if (on) z.d.replaceChildren(t, z.label.slice(cp.typed.length));
  }
}
// A real-looking click: frameworks (React, YouTube's Polymer, menus) often act on pointer/mouse down, not click.
function activate(e, newTab) {
  const a = e.closest("a[href]");
  if (newTab && a && /^https?:/.test(a.href)) return post({ t: "open", url: a.href });
  const tag = e.tagName;
  const textual = tag === "TEXTAREA" || e.isContentEditable || (tag === "INPUT" && !/^(button|submit|reset|checkbox|radio|file|image|color|range)$/i.test(e.type));
  userActed = true; // choosing a hint is deliberate, so it may focus a text box
  if (textual) { e.focus(); if (e.select) try { e.select(); } catch (_) {} return; }
  if (tag === "SELECT") { e.focus(); try { e.showPicker(); } catch (_) {} return; }
  kbArm(false);
  const r = e.getBoundingClientRect();
  const x = r.left + Math.min(r.width / 2, 40), y = r.top + r.height / 2;
  // Like a real mouse, send the events to the innermost thing under the pointer (handlers often live on a child).
  const root = e.getRootNode().elementFromPoint ? e.getRootNode() : document, hit = root.elementFromPoint(x, y);
  const t = hit && e.contains(hit) ? hit : e;
  const base = { bubbles: true, cancelable: true, composed: true, view: window, clientX: x, clientY: y, screenX: x, screenY: y, button: 0 };
  const ptr = { ...base, pointerId: 1, pointerType: "mouse", isPrimary: true };
  t.dispatchEvent(new PointerEvent("pointerover", ptr)); t.dispatchEvent(new MouseEvent("mouseover", base));
  t.dispatchEvent(new PointerEvent("pointerdown", { ...ptr, buttons: 1 })); t.dispatchEvent(new MouseEvent("mousedown", { ...base, buttons: 1 }));
  try { e.focus({ preventScroll: true }); } catch (_) {}
  t.dispatchEvent(new PointerEvent("pointerup", ptr)); t.dispatchEvent(new MouseEvent("mouseup", base));
  t.click();
}

// ---------- after a keyboard click (f, or Enter in a text box) the cursor lands in the text box that shows up ----------
// Same page: any box that wasn't on screen before (a reply box, a dialog, a search field that opens). A new page or URL:
// only boxes that are clearly the point of it (sign-in, checkout, a big compose box, a dialog, or what the page itself
// tried to focus), never a header search bar or a feed's composer, so j/k keep scrolling articles.
const kb = { on: false, at: 0, wait: 0, href: "", before: null, asked: null, timer: 0, until: 0, touched: false, mo: null, raf: 0 };
const SIDE_AREAS = "header, nav, footer, aside, [role=banner], [role=navigation], [role=contentinfo], [role=complementary], [role=search]";
const DIALOG = "dialog, [role=dialog], [role=alertdialog], [aria-modal=true]";
const SEARCHY = /search|query|keyword|^q$|^s$/i;
const FORM_FIELD = /name|email|password|one-time-code|tel|address|postal|cc-|organization/i;
function typable(el) {
  if (el.disabled || el.readOnly) return false;
  if (el.tagName === "INPUT") return /^(text|email|password|search|tel|url|number)$/.test(el.type);
  if (el.tagName === "TEXTAREA") return true;
  return el.isContentEditable && !(el.parentElement && el.parentElement.isContentEditable);
}
function boxesOnScreen() {
  const out = [];
  for (const el of document.querySelectorAll("input, textarea, [contenteditable]")) {
    if (!typable(el)) continue;
    const r = el.getBoundingClientRect();
    if (r.width >= 8 && r.height >= 8 && r.bottom > 0 && r.right > 0 && r.top < innerHeight && r.left < innerWidth) out.push({ el, r });
  }
  return out;
}
function searchy(el) {
  return el.type === "search" || el.getAttribute("role") === "searchbox" || SEARCHY.test(el.name || "") || SEARCHY.test(el.id || "")
    || /search/i.test((el.placeholder || "") + " " + (el.getAttribute("aria-label") || ""))
    || !!(el.form && /search|results/i.test(el.form.getAttribute("action") || ""));
}
function pointOfPage(el, r) {
  if (el.closest(SIDE_AREAS) || searchy(el) || (el.value !== undefined ? el.value : el.textContent.trim())) return false;
  if (el.tagName === "INPUT" && /^(email|password|tel)$/.test(el.type)) return true;
  if (FORM_FIELD.test(el.getAttribute("autocomplete") || "") || (el.form && el.form.querySelector("input[type=password]"))) return true;
  return el.tagName === "TEXTAREA" && r.width >= 300 && r.height >= 60;
}
function pickBox() {
  const a = kb.asked;
  if (a && a.isConnected && typable(a) && a.getClientRects().length) return a;
  const samePage = kb.before && location.href === kb.href;
  for (const { el, r } of boxesOnScreen()) {
    if (kb.before && kb.before.has(el)) continue;
    if (!samePage && !el.closest(DIALOG) && !pointOfPage(el, r)) continue;
    if (getComputedStyle(el).visibility === "visible" && hitsElement(el, r)) return el;
  }
  return null;
}
function kbCheck() {
  clearTimeout(kb.timer); kb.timer = 0; kb.raf = 0;
  const waited = performance.now() - kb.at;
  if (!kb.on || waited > kb.wait) return kbOff();
  // Never pull the cursor out of a box you're already in.
  const el = editable(deepActive()) ? null : pickBox();
  if (el) {
    kbOff();
    userActed = true;
    el.focus({ preventScroll: true });
    if (el.setSelectionRange) try { el.setSelectionRange(el.value.length, el.value.length); } catch (_) {}
    return;
  }
  kb.timer = setTimeout(kbCheck, Math.min(50 + waited / 8, 250)); // backstop for changes the observer can't see (CSS transitions)
}
function kbArm(newPage) {
  if (cfg.vim.jump_to_text_box === false || (newPage && kb.touched)) return;
  clearTimeout(kb.timer);
  Object.assign(kb, { on: true, at: performance.now(), wait: newPage ? 5000 : 2000, href: location.href,
    before: newPage ? null : new Set(boxesOnScreen().map((b) => b.el)), asked: newPage ? kb.asked : null });
  // Check the frame after the page changes, so a box is focused the moment it appears.
  if (!kb.mo) kb.mo = new MutationObserver(() => { if (kb.on && !kb.raf) kb.raf = requestAnimationFrame(kbCheck); });
  kb.mo.observe(document, { childList: true, subtree: true, attributes: true });
  kb.timer = setTimeout(kbCheck, newPage ? 0 : 16);
  if (newPage) return;
  kb.until = kb.at + 6000;
  post({ t: "keyed", on: true }); // so the page this leads to (even on another site) knows you got there by keyboard
}
function kbOff() { kb.on = false; clearTimeout(kb.timer); kb.timer = 0; cancelAnimationFrame(kb.raf); kb.raf = 0; if (kb.mo) kb.mo.disconnect(); }
// Anything you do yourself in the meantime (a key, the mouse, scrolling) wins.
function kbCancel(e) {
  if (!e.isTrusted || /^(Shift|Control|Alt|Meta|CapsLock)$/.test(e.key || "")) return;
  kb.touched = true;
  kbOff();
  if (performance.now() < kb.until) { kb.until = 0; post({ t: "keyed", on: false }); }
}
addEventListener("keydown", kbCancel, true);
addEventListener("mousedown", kbCancel, true);
addEventListener("wheel", kbCancel, { capture: true, passive: true });
if (cfg.vim.enabled && cfg.vim.jump_to_text_box !== false) post({ t: "arrived" });

// ---------- find: every match highlighted, a count, and a minimap of the whole page ----------
const fnd = { bar: null, input: null, count: null, items: [], cur: -1, map: null, sil: null, k: 1, timer: 0, onScroll: null, raf: 0, last: "" };
const canHighlight = typeof Highlight !== "undefined" && typeof CSS !== "undefined" && CSS.highlights;
function findScroller() { const s = scroller(); return s === document.body ? document.scrollingElement : s; }
function docY(rect, s) { return s === document.scrollingElement ? rect.top + s.scrollTop : rect.top - s.getBoundingClientRect().top + s.scrollTop; }
function ensureFindStyle() { if (!hasPageStyle("__valerie_find_style")) setPageStyle("__valerie_find_style", findCss(), true); }
// find.match_case / find.whole_words: the bar's Aa and W, also Alt+C and Alt+W while typing.
const WORD_CHAR = /[\p{L}\p{N}_]/u;
const FIND_SKIP = new Set(["SCRIPT", "STYLE", "NOSCRIPT", "TEXTAREA", "TEMPLATE", "VALERIE-UI"]);
const FIND_INLINE = new Set("A ABBR ACRONYM B BDI BDO BIG CITE CODE DATA DEL DFN EM FONT I INS KBD LABEL MARK NOBR Q RUBY S SAMP SLOT SMALL SPAN STRIKE STRONG SUB SUP TIME TT U VAR WBR".split(" "));
// Letters that people type one way and pages write another (the same length, so places in the text still fit).
const findFold = (t, exact) => { t = t.replace(/[\u2018\u2019\u201b\u02bc]/g, "'").replace(/[\u201c\u201d\u201f]/g, '"'); const low = exact ? t : t.toLowerCase(); return low.length === t.length ? low : t.replace(/[^\u0130]/g, (c) => c.toLowerCase()); };
// The page's text in reading order, in stretches that no paragraph, cell or box breaks up: [{ text, parts: [{ at, node, map }] }].
// White space counts once, as it looks on screen; `map` says where each letter was when that moved them.
function findRuns(root) {
  const runs = [];
  let text = "", parts = [];
  const cut = () => { if (text.trim()) runs.push({ text, parts }); text = ""; parts = []; };
  const add = (node) => {
    const d = node.data;
    if (!/[\s\u00ad\u200b]{2}|[\t\n\r\f\u00a0\u00ad\u200b]/.test(d) && !(d[0] === " " && (!text || text.endsWith(" ")))) { if (d) { parts.push({ at: text.length, node, map: null }); text += d; } return; }
    const map = [];
    let t = "", space = !text || text.endsWith(" ");
    for (let i = 0; i < d.length; i++) {
      const c = d[i];
      if (c === "\u00ad" || c === "\u200b") continue;
      if (/\s/.test(c)) { if (space) continue; space = true; t += " "; } else { space = false; t += c; }
      map.push(i);
    }
    if (t) { parts.push({ at: text.length, node, map }); text += t; }
  };
  const walk = (top) => {
    let n = top.firstChild;
    while (n) {
      let into = null;
      if (n.nodeType === 3) add(n);
      else if (n.nodeType === 1 && !FIND_SKIP.has(n.nodeName)) {
        const flows = FIND_INLINE.has(n.nodeName) || n.nodeName.includes("-");
        if (!flows) cut();
        if (n.shadowRoot) { cut(); walk(n.shadowRoot); cut(); }
        if (n.nodeName === "IFRAME" || n.nodeName === "FRAME") { try { if (n.contentDocument && n.contentDocument.body) walk(n.contentDocument.body); } catch (_) {} cut(); }
        else into = n.firstChild;
      }
      if (into) { n = into; continue; }
      while (n && !n.nextSibling) { n = n.parentNode; if (n === top || !n) { n = null; break; } if (!FIND_INLINE.has(n.nodeName) && !n.nodeName.includes("-")) cut(); }
      if (n) { n = n.nextSibling; }
    }
  };
  walk(root); cut();
  return runs;
}
// Text that belongs together in the page's source can still be two boxes on screen (the items of a flex row).
function findFlows(range, nodes) {
  const top = range.commonAncestorContainer;
  for (const n of nodes) for (let e = n.parentElement; e && e !== top; e = e.parentElement) if (!/^(inline|contents|ruby)/.test(getComputedStyle(e).display)) return false;
  return true;
}
// How far a frame's own page sits from the corner of the window.
function frameTop(node) {
  let y = 0;
  for (let w = node.ownerDocument.defaultView; w && w !== window && w.frameElement; w = w.parent) y += w.frameElement.getBoundingClientRect().top + w.frameElement.clientTop;
  return y;
}
function searchPage(q) {
  const out = [], exact = !!fnd.matchCase, whole = !!fnd.wholeWords, s = findScroller();
  const needle = findFold(q.replace(/[\u00ad\u200b]/g, "").replace(/\s+/g, " "), exact);
  if (!needle || !document.body) return out;
  for (const run of findRuns(document.body)) {
    const text = findFold(run.text, exact);
    let p = 0;
    for (let i = text.indexOf(needle); i !== -1 && out.length < 3000; i = text.indexOf(needle, i + needle.length)) {
      const end = i + needle.length - 1;
      if (whole && (WORD_CHAR.test(text[i - 1] || "") || WORD_CHAR.test(text[end + 1] || ""))) continue;
      while (p + 1 < run.parts.length && run.parts[p + 1].at <= i) p++;
      let l = p;
      while (l + 1 < run.parts.length && run.parts[l + 1].at <= end) l++;
      const a = run.parts[p], b = run.parts[l], place = (x, k) => x.map ? x.map[k - x.at] : k - x.at;
      const range = a.node.ownerDocument.createRange(); range.setStart(a.node, place(a, i)); range.setEnd(b.node, place(b, end) + 1);
      if (l > p && !findFlows(range, run.parts.slice(p, l + 1).map((x) => x.node))) continue;
      const r = range.getBoundingClientRect();
      if (!r.width && !r.height) continue;
      const dy = a.node.ownerDocument === document ? 0 : frameTop(a.node);
      out.push({ range, y: docY({ top: r.top + dy }, s), h: r.height });
    }
    if (out.length >= 3000) break;
  }
  return out;
}
// Marks are kept per page (a frame has its own), and a web component needs the marks' colours inside it too.
const findMarked = new Set();
function clearHighlights() {
  for (const w of findMarked) try { w.CSS.highlights.delete("valerie-find"); w.CSS.highlights.delete("valerie-find-current"); } catch (_) {}
  findMarked.clear();
}
function findCss() {
  const f = cfg.find || {};
  return `::highlight(valerie-find){background-color:${f.highlight_color || "rgba(255,206,64,.55)"};color:inherit}::highlight(valerie-find-current){background-color:${f.current_color || "#ff9632"};color:#000}`;
}
const findStyled = new WeakSet();
function styleMarksIn(range) {
  const root = range.startContainer.getRootNode();
  if (root === document || findStyled.has(root)) return;
  findStyled.add(root);
  try { const sheet = new (range.startContainer.ownerDocument.defaultView.CSSStyleSheet)(); sheet.replaceSync(findCss()); root.adoptedStyleSheets = [...root.adoptedStyleSheets, sheet]; } catch (_) {}
}
function selectMatch(range) {
  try { const sel = range.startContainer.ownerDocument.defaultView.getSelection(); sel.removeAllRanges(); sel.addRange(range); } catch (_) {}
}
function paintHighlights() {
  const cur = fnd.items[fnd.cur];
  if (!canHighlight) { window.getSelection().removeAllRanges(); if (cur) selectMatch(cur.range); return; }
  clearHighlights();
  const mark = (name, items) => {
    const by = new Map();
    for (const m of items) { const w = m.range.startContainer.ownerDocument.defaultView; if (!w) continue; styleMarksIn(m.range); by.has(w) ? by.get(w).push(m.range) : by.set(w, [m.range]); }
    for (const [w, ranges] of by) { findMarked.add(w); const h = new w.Highlight(); for (const r of ranges) h.add(r); w.CSS.highlights.set(name, h); }
  };
  if (!(cfg.find && cfg.find.highlight_all === false)) mark("valerie-find", fnd.items);
  if (cur) mark("valerie-find-current", [cur]);
}
// A match in a box or frame that scrolls by itself, or null when only the page has to scroll.
function innerBoxOf(node, s) {
  if (node.ownerDocument !== document) return node.parentElement;
  for (let e = node.parentElement || node.getRootNode().host; e && e !== s && e !== document.body && e !== document.documentElement; e = e.parentElement || (e.getRootNode && e.getRootNode().host))
    if (e.scrollHeight > e.clientHeight + 1 && /auto|scroll/.test(getComputedStyle(e).overflowY)) return node.parentElement || node.getRootNode().host;
  return null;
}
function goToMatch(i) {
  const n = fnd.items.length;
  fnd.bar.classList.toggle("question", wantsAsk(fnd.input.value));
  if (!n) { fnd.cur = -1; fnd.count.textContent = fnd.input.value ? "No results" : ""; paintHighlights(); drawMinimap(); return; }
  fnd.cur = ((i % n) + n) % n;
  const m = fnd.items[fnd.cur], s = findScroller();
  const view = s === document.scrollingElement ? innerHeight : s.clientHeight, box = innerBoxOf(m.range.startContainer, s);
  if (box) box.scrollIntoView({ block: "center", behavior: "instant" });
  else if (m.y < s.scrollTop + 40 || m.y + m.h > s.scrollTop + view - 40) {
    s.scrollTo({ top: Math.max(0, m.y - view / 2), behavior: cfg.vim.smooth_scroll === false ? "instant" : "smooth" });
  }
  fnd.count.textContent = (fnd.cur + 1) + " of " + n;
  paintHighlights(); drawMinimap();
}
function runSearch() {
  fnd.query = fnd.input.value;
  if (fnd.query) fnd.last = fnd.query;
  fnd.items = searchPage(fnd.query);
  // Start from the first match at or below the top of the screen, like other browsers.
  const s = findScroller(), top = s.scrollTop;
  const first = fnd.items.findIndex((m) => m.y >= top);
  goToMatch(first === -1 ? 0 : first);
}
// The minimap: a silhouette of the page's text and images, match marks, and the visible area.
function buildSilhouette() {
  if (!fnd.map) return;
  const s = findScroller(), dpr = devicePixelRatio || 1;
  const W = fnd.map.clientWidth, H = fnd.map.clientHeight, total = Math.max(s.scrollHeight, 1);
  fnd.k = Math.min(H / total, 0.25);
  const kx = W / Math.max(s.scrollWidth || innerWidth, 1);
  const off = document.createElement("canvas"); off.width = W * dpr; off.height = H * dpr;
  const g = off.getContext("2d"); g.scale(dpr, dpr);
  const blocks = document.body ? document.body.querySelectorAll("p,h1,h2,h3,h4,h5,h6,li,pre,blockquote,td,th,dt,dd,img,video,figure,input,button,textarea") : [];
  let n = 0;
  for (const el of blocks) {
    if (++n > 15000) break;
    const r = el.getBoundingClientRect();
    if (r.width < 2 || r.height < 2) continue;
    const y = docY(r, s) * fnd.k, x = (r.left + (s === document.scrollingElement ? s.scrollLeft : 0)) * kx;
    const media = /^(IMG|VIDEO|FIGURE|SVG)$/i.test(el.tagName), heading = /^H[1-6]$/.test(el.tagName);
    g.fillStyle = media ? "rgba(255,255,255,.14)" : heading ? "rgba(255,255,255,.55)" : "rgba(255,255,255,.28)";
    if (media) g.fillRect(x, y, Math.max(r.width * kx, 2), Math.max(r.height * fnd.k, 1));
    else {
      // Text reads as lines: one bar per line of the block, like a code minimap.
      const lineH = Math.max(r.height * fnd.k / Math.max(1, Math.round(r.height / 22)), 0.8);
      for (let ly = y; ly < y + r.height * fnd.k - 0.2; ly += lineH * 1.6) g.fillRect(x, ly, Math.max(r.width * kx * 0.92, 2), Math.min(lineH, 2));
    }
  }
  fnd.sil = off;
}
function drawMinimap() {
  if (!fnd.map) return;
  cancelAnimationFrame(fnd.raf);
  fnd.raf = requestAnimationFrame(() => {
    const c = fnd.map, dpr = devicePixelRatio || 1, W = c.clientWidth, H = c.clientHeight, s = findScroller();
    if (c.width !== W * dpr || c.height !== H * dpr) { c.width = W * dpr; c.height = H * dpr; }
    const g = c.getContext("2d"); g.setTransform(dpr, 0, 0, dpr, 0, 0); g.clearRect(0, 0, W, H);
    if (fnd.sil) g.drawImage(fnd.sil, 0, 0, W, H);
    const view = s === document.scrollingElement ? innerHeight : s.clientHeight;
    g.fillStyle = "rgba(255,255,255,.10)"; g.fillRect(0, s.scrollTop * fnd.k, W, Math.max(view * fnd.k, 6));
    g.strokeStyle = "rgba(255,255,255,.35)"; g.lineWidth = 1; g.strokeRect(0.5, s.scrollTop * fnd.k + 0.5, W - 1, Math.max(view * fnd.k, 6) - 1);
    // Matches as slim ticks on the right (like an editor's overview ruler) so the page silhouette stays readable.
    g.fillStyle = (cfg.find || {}).highlight_color || "rgba(255,206,64,.85)";
    for (const m of fnd.items) g.fillRect(W * 0.55, m.y * fnd.k - 0.75, W * 0.45, 1.5);
    const cur = fnd.items[fnd.cur];
    if (cur) { g.fillStyle = (cfg.find || {}).current_color || "#ff9632"; g.fillRect(0, cur.y * fnd.k - 1.5, W, 3); }
  });
}
function minimapScrollTo(e) {
  const s = findScroller(), r = fnd.map.getBoundingClientRect();
  const view = s === document.scrollingElement ? innerHeight : s.clientHeight;
  s.scrollTo({ top: Math.max(0, (e.clientY - r.top) / fnd.k - view / 2), behavior: "instant" });
}
function openFind(initial) {
  const root = ui();
  ensureFindStyle();
  if (!fnd.bar) {
    for (const el of root.querySelectorAll(".find, .minimap")) el.remove(); // a bar still easing out from the last close
    const minimap = !cfg.find || cfg.find.minimap !== false;
    fnd.bar = document.createElement("div"); fnd.bar.className = "find" + (minimap ? " with-map" : "");
    fnd.input = document.createElement("input"); fnd.input.placeholder = "Find in page";
    fnd.count = document.createElement("span"); fnd.count.className = "count";
    fnd.ask = document.createElement("span"); fnd.ask.className = "ask"; fnd.ask.textContent = "Ask ↵";
    const f = cfg.find || {}, alt = /Mac/.test(navigator.platform) ? "⌥" : "Alt+";
    if (fnd.matchCase === undefined) { fnd.matchCase = !!f.match_case; fnd.wholeWords = !!f.whole_words; }
    fnd.opts = {};
    const opt = (key, label, tip) => {
      const b = document.createElement("button"); b.type = "button"; b.tabIndex = -1; b.className = "opt"; b.textContent = label; b.title = tip;
      b.setAttribute("aria-label", tip); b.setAttribute("aria-pressed", String(!!fnd[key]));
      b.classList.toggle("on", !!fnd[key]);
      b.addEventListener("mousedown", (e) => { e.preventDefault(); toggleFindOption(key); });
      fnd.opts[key] = b;
      return b;
    };
    const opts = f.option_buttons === false ? [] : [opt("matchCase", "Aa", "Match case (" + alt + "C)"), opt("wholeWords", "W", "Whole words (" + alt + "W)")];
    const close = [];
    if (f.close_button !== false) {
      const x = document.createElement("button"); x.type = "button"; x.tabIndex = -1; x.className = "close"; x.textContent = "✕";
      x.title = "Close"; x.setAttribute("aria-label", "Close find bar");
      x.addEventListener("mousedown", (e) => { e.preventDefault(); closeAnswer(); closeFind(); });
      close.push(x);
    }
    fnd.bar.append(fnd.input, fnd.count, ...opts, fnd.ask, ...close);
    root.appendChild(fnd.bar);
    enter(fnd.bar, "find_bar", [{ opacity: 0, transform: "translateY(-8px)" }, { opacity: 1, transform: "none" }], 140);
    fnd.input.addEventListener("keydown", (e) => {
      e.stopPropagation();
      if (e.isComposing || e.keyCode === 229) return; // an input method's own Enter or Esc
      if (e.altKey && !e.metaKey && !e.ctrlKey && (e.code === "KeyC" || e.code === "KeyW")) { e.preventDefault(); return toggleFindOption(e.code === "KeyC" ? "matchCase" : "wholeWords"); }
      if (e.key === "Enter") {
        e.preventDefault(); clearTimeout(fnd.timer);
        const stale = fnd.query !== fnd.input.value, a = cfg.ai || {};
        if (stale) runSearch();
        const forced = a.ask_in_find && a.find_ask_shortcut !== false && (isMac ? e.metaKey : e.ctrlKey) && fnd.input.value.trim();
        if (!e.shiftKey && (forced || wantsAsk(fnd.input.value))) askPage(fnd.input.value.trim());
        else {
          if (!stale) goToMatch(fnd.cur + (e.shiftKey ? -1 : 1));
          // Nothing to go to: the bar shakes its head.
          if (!fnd.items.length && fnd.input.value && anim("find_bar")) fnd.bar.animate([0, -5, 5, -3, 2, 0].map((x) => ({ transform: `translateX(${x}px)` })), { duration: 250, easing: "ease-out" });
        }
      }
      if (e.key === "Escape") { e.preventDefault(); closeAnswer(); closeFind(); }
    }, true);
    fnd.input.addEventListener("input", () => {
      clearTimeout(fnd.timer); fnd.timer = setTimeout(runSearch, 90);
      fnd.bar.classList.toggle("question", isQuestion(fnd.input.value));
    });
    if (minimap) {
      fnd.map = document.createElement("canvas"); fnd.map.className = "minimap";
      root.appendChild(fnd.map);
      enter(fnd.map, "find_bar", [{ opacity: 0, transform: "translateX(16px)" }, { opacity: 1, transform: "none" }], 160);
      let dragging = false;
      fnd.map.addEventListener("mousedown", (e) => { dragging = true; minimapScrollTo(e); e.preventDefault(); });
      fnd.onMove = (e) => { if (dragging) minimapScrollTo(e); };
      fnd.onUp = () => { dragging = false; };
      addEventListener("mousemove", fnd.onMove, true);
      addEventListener("mouseup", fnd.onUp, true);
      // Draw the page silhouette after the find box is on screen, so typing never waits for it.
      setTimeout(() => { buildSilhouette(); drawMinimap(); }, 30);
    }
    fnd.onScroll = () => drawMinimap();
    fnd.onResize = () => { if (fnd.bar) { buildSilhouette(); runSearch(); } };
    addEventListener("scroll", fnd.onScroll, true);
    addEventListener("resize", fnd.onResize);
  }
  if (initial) fnd.input.value = initial;
  fnd.bar.classList.toggle("question", isQuestion(fnd.input.value));
  if (fnd.input.value) runSearch(); else drawMinimap();
  setTimeout(() => { fnd.input.focus(); fnd.input.select(); }, 0);
}
function toggleFindOption(key) {
  fnd[key] = !fnd[key];
  if (fnd.opts && fnd.opts[key]) { fnd.opts[key].classList.toggle("on", fnd[key]); fnd.opts[key].setAttribute("aria-pressed", String(fnd[key])); }
  if (fnd.input) { runSearch(); fnd.input.focus(); }
}
// Find Next / Find Previous: step through the matches, or bring back the last search (or the selected text).
function findStep(d) {
  if (fnd.bar && fnd.items.length) return goToMatch(fnd.cur + d);
  openFind(fnd.last || String(getSelection()).trim());
}
function closeFind() {
  if (!fnd.bar) return;
  leave(fnd.bar, "find_bar", [{ opacity: 1, transform: "none" }, { opacity: 0, transform: "translateY(-4px)" }], 100);
  if (fnd.map) leave(fnd.map, "find_bar", [{ opacity: 1, transform: "none" }, { opacity: 0, transform: "translateX(8px)" }], 100);
  removeEventListener("scroll", fnd.onScroll, true);
  if (fnd.onMove) removeEventListener("mousemove", fnd.onMove, true);
  if (fnd.onUp) removeEventListener("mouseup", fnd.onUp, true);
  if (fnd.onResize) removeEventListener("resize", fnd.onResize);
  cancelAnimationFrame(fnd.raf);
  clearHighlights();
  // Leave the current match selected so ⌘C copies it, like other browsers.
  const cur = fnd.items[fnd.cur];
  if (cur) selectMatch(cur.range);
  Object.assign(fnd, { bar: null, input: null, count: null, items: [], cur: -1, map: null, sil: null, query: "", onMove: null, onUp: null, onResize: null });
}

// ---------- don't let pages grab focus before you've touched them (keeps vim keys working) ----------
let userActed = false;
addEventListener("mousedown", (e) => { if (e.isTrusted) userActed = true; }, true);
addEventListener("touchstart", (e) => { if (e.isTrusted) userActed = true; }, true);
document.addEventListener("focusin", (e) => {
  if (userActed || !cfg.vim.enabled || cfg.vim.block_autofocus === false || excluded()) return;
  const t = e.composedPath ? e.composedPath()[0] : e.target;
  if (editable(t)) { kb.asked = t; t.blur(); }
}, true);

// ---------- tab numbers: hold ⌘ (Ctrl elsewhere) a moment and the sidebar shows each tab's number key ----------
const MOD_KEY = /Mac/.test(navigator.platform) ? "Meta" : "Control";
let modTimer = 0, modShown = false;
function modUp() { clearTimeout(modTimer); if (cfg.tab_numbers) { modShown = false; post({ t: "mod_held", on: false }); } }
addEventListener("pointerdown", () => clearTimeout(modTimer), true);
addEventListener("keydown", (e) => {
  if (!e.isTrusted || e.key !== MOD_KEY) return clearTimeout(modTimer);
  if (e.repeat || !cfg.tab_numbers || e.shiftKey || e.altKey || (MOD_KEY === "Meta" ? e.ctrlKey : e.metaKey)) return;
  clearTimeout(modTimer); modTimer = setTimeout(() => { modShown = true; post({ t: "mod_held", on: true }); }, cfg.tab_numbers_delay_ms ?? 600);
}, true);
addEventListener("keyup", (e) => { if (e.isTrusted && e.key === MOD_KEY) modUp(); }, true);
addEventListener("blur", () => { if (modShown) modUp(); });

// ---------- gestures.swipe_back_closes_tab: a swipe back on a link's tab, from its first page, closes it ----------
const SWIPE_CLOSE_PX = 160;
const swipe = { acc: 0, timer: 0, mark: null, vertAt: 0 };
function scrollsLeft(t) {
  for (let n = t; n && n.nodeType === 1; n = n.parentElement || (n.getRootNode && n.getRootNode().host)) if (n.scrollLeft > 0) return true;
  return (document.scrollingElement || document.documentElement).scrollLeft > 0;
}
function swipeMark(p) {
  if (!swipe.mark) { swipe.mark = document.createElement("div"); swipe.mark.className = "swipe-x"; swipe.mark.textContent = "×"; swipe.mark.setAttribute("aria-hidden", "true"); ui().appendChild(swipe.mark); }
  const q = Math.min(p, 1);
  swipe.mark.style.transform = `translate(${q * 60 - 44}px, -50%) scale(${0.7 + q * 0.3})`;
  swipe.mark.style.opacity = String(q);
  swipe.mark.classList.toggle("ready", p >= 1);
}
function swipeEnd() {
  const done = swipe.acc <= -SWIPE_CLOSE_PX;
  swipe.acc = 0;
  if (swipe.mark) { swipe.mark.remove(); swipe.mark = null; }
  if (done) post({ t: "swipe_close" });
}
addEventListener("wheel", (e) => {
  if (!cfg.swipe_closes || !e.isTrusted || history.length > 1 || e.ctrlKey) return;
  const sideways = Math.abs(e.deltaX) > Math.abs(e.deltaY) * 1.5;
  if (!sideways) swipe.vertAt = e.timeStamp;
  // A new swipe starts sideways and back, not just after scrolling up or down, and not where the page scrolls left.
  if (!swipe.acc && !(sideways && e.deltaX < 0 && e.timeStamp - swipe.vertAt > 300 && !scrollsLeft(e.target))) return;
  swipe.acc = Math.min(0, swipe.acc + e.deltaX * (e.deltaMode === 1 ? 16 : 1));
  clearTimeout(swipe.timer); swipe.timer = setTimeout(swipeEnd, 200);
  if (swipe.acc < 0) swipeMark(-swipe.acc / SWIPE_CLOSE_PX);
}, { passive: true, capture: true });

// ---------- key handling ----------
function editable(e) {
  if (!e) return false;
  if (e.isContentEditable) return true;
  if (e.tagName === "TEXTAREA" || e.tagName === "SELECT") return true;
  if (e.tagName === "INPUT") return !/^(button|submit|checkbox|radio|reset|range|color|file|image)$/i.test(e.type);
  return false;
}
function deepActive() { let a = document.activeElement; while (a && a.shadowRoot && a.shadowRoot.activeElement) a = a.shadowRoot.activeElement; return a; }
function excluded() { const h = location.hostname; return (cfg.vim.excluded_hosts || []).some((x) => h === x || h.endsWith("." + x)); }
// On vim.pass_at_edge sites a scroll key with nowhere left to go reaches the page (k at the top pauses YouTube).
function passAtEdge(dx, dy) {
  const h = location.hostname;
  if (!(cfg.vim.pass_at_edge || []).some((x) => h === x || h.endsWith("." + x)) || glide.raf || hold.key) return false;
  const el = scroller();
  if (dy) return dy < 0 ? el.scrollTop <= 0 : el.scrollTop >= el.scrollHeight - el.clientHeight - 1;
  return dx < 0 ? el.scrollLeft <= 0 : el.scrollLeft >= el.scrollWidth - el.clientWidth - 1;
}

function run(action) {
  if (typeof action === "string" && PAGE_ACTIONS.has(action)) {
    const h = innerHeight;
    switch (action) {
      case "scroll_down": return scrollBy(0, step());
      case "scroll_up": return scrollBy(0, -step());
      case "scroll_left": return scrollBy(-step(), 0);
      case "scroll_right": return scrollBy(step(), 0);
      case "half_page_down": return scrollBy(0, h / 2);
      case "half_page_up": return scrollBy(0, -h / 2);
      case "top": return scrollToEdge(true);
      case "bottom": return scrollToEdge(false);
      case "hints": return startHints(false);
      case "hints_new_tab": return startHints(true);
      case "copy_mode": return startCopy();
      case "insert": mode = "insert"; return toast(cfg.escape_hints ? "-- INSERT -- (esc to leave)" : "-- INSERT --");
      case "find": return openFind();
    }
  }
  const cmd = typeof action === "string" ? { cmd: action === "yank_url" ? "copy_url" : action } : action;
  post({ t: "cmd", cmd });
}

window.addEventListener("keydown", (e) => {
  // Only real keys: a page's (or an agent's) made-up "x" mustn't close the tab.
  if (!e.isTrusted || !cfg.vim.enabled || e.defaultPrevented && mode !== "hints" && mode !== "copy") return;
  // Typing in Valerie's own UI (find box, prompts) lives in a closed shadow root the page can't see into.
  if (mode !== "hints" && mode !== "copy" && inOurUi(e)) return;
  if (e.isTrusted && (latinKey(e) === "i" || e.key === "Tab" || e.key === "/")) userActed = true; // deliberate moves into fields
  if (e.isTrusted && e.key === "Enter" && mode === "normal" && !e.shiftKey && !e.metaKey && !e.ctrlKey && !e.altKey && !e.isComposing
    && (deepActive() || {}).tagName === "INPUT" && editable(deepActive()) && !excluded()) kbArm(false);
  // Shortcuts with ⌘/Ctrl/Alt still work while hints show; they end hints.
  if (mode === "hints" && (e.metaKey || e.ctrlKey || e.altKey)) { if (!/^(Meta|Control|Alt|Shift)$/.test(e.key)) { stayOff(); stopHints(); } return; }
  if (mode === "hints") { e.preventDefault(); e.stopImmediatePropagation(); return hintKey(latinKey(e)); }
  if (mode === "copy" && !e.metaKey && !e.ctrlKey && !e.altKey) { e.preventDefault(); e.stopImmediatePropagation(); return copyKey(e); }
  if (e.metaKey || e.ctrlKey || e.altKey || e.isComposing) return;
  if (e.key === "Escape" && hintStay) { stayOff(); return; }
  if (e.key === "Escape") {
    const a = deepActive();
    if (mode === "insert") { mode = "normal"; toast("-- NORMAL --"); }
    else if (!editable(a) && !buffer) post({ t: "cmd", cmd: { cmd: "close_peek" } });
    if (editable(a)) a.blur();
    buffer = ""; return;
  }
  if (mode === "insert" || editable(deepActive()) || excluded()) return;
  if (e.key.length !== 1) return;
  const pressed = latinKey(e), b = cfg.vim.bindings, next = buffer + pressed;
  // Key repeat on a scroll key means it's being held: switch to accelerating continuous scrolling.
  const HOLDS = { scroll_down: [0, 1], scroll_up: [0, -1], scroll_left: [-1, 0], scroll_right: [1, 0] };
  if (!buffer && HOLDS[b[pressed]]) {
    if (!e.repeat && passAtEdge(...HOLDS[b[pressed]])) return;
    e.preventDefault(); e.stopImmediatePropagation();
    if (cfg.vim.hold_to_accelerate === false) return run(b[pressed]);
    if (e.repeat || hold.key) return; // already gliding or holding
    // A tap glides one step; still down after hold_delay_ms means it's being held, without waiting for key repeat.
    run(b[pressed]);
    const key = pressed.toLowerCase(), dir = HOLDS[b[pressed]];
    clearTimeout(holdTimer);
    holdTimer = setTimeout(() => { if (keysDown.has(key)) startHold(key, ...dir); }, cfg.vim.hold_delay_ms ?? 180);
    return;
  }
  const keys = Object.keys(b).filter((k) => b[k] != null);
  clearTimeout(bufferTimer);
  if (b[next] != null && !keys.some((k) => k !== next && k.startsWith(next))) { buffer = ""; e.preventDefault(); e.stopImmediatePropagation(); return run(b[next]); }
  if (keys.some((k) => k.startsWith(next))) {
    buffer = next; e.preventDefault(); e.stopImmediatePropagation();
    bufferTimer = setTimeout(() => { if (b[buffer] != null) run(b[buffer]); buffer = ""; }, cfg.vim.key_timeout_ms || 700);
    return;
  }
  buffer = "";
  if (b[pressed] != null && !keys.some((k) => k !== pressed && k.startsWith(pressed))) { e.preventDefault(); e.stopImmediatePropagation(); run(b[pressed]); }
}, true);

// ---------- boosts (per-site CSS from the config dir; boost JS is run natively after load) ----------
// Plugin `matches` use the same rules as routes: hosts cover subdomains; patterns with "://" match the URL.
function globMatch(p, text) { return new RegExp("^" + p.toLowerCase().replace(/[.+?^${}()|[\]\\]/g, "\\$&").replace(/\*/g, ".*") + "$").test(text.toLowerCase()); }
function pluginMatches(patterns) {
  if (!patterns || !patterns.length) return /^https?:/.test(location.href);
  const h = location.hostname;
  return patterns.some((p) => p.includes("://") ? globMatch(p, location.href) : globMatch(p, h) || globMatch("*." + p, h));
}
function applyBoostCss() {
  const h = location.hostname.toLowerCase(), b = cfg.boost_css || {};
  const css = Object.keys(b).filter((k) => h === k || h.endsWith("." + k)).map((k) => b[k])
    .concat((cfg.plugin_css || []).filter((p) => pluginMatches(p.matches) && (!(p.spaces || []).length || p.spaces.includes(cfg.space))).map((p) => p.css))
    .concat((cfg.hide_rules || []).filter((r) => !r.site || pluginMatches([r.site])).map((r) => r.selector + " { display: none !important; }")).join("\n");
  setPageStyle("__valerie_boost", css, true);
}
if (document.documentElement) applyBoostCss(); else document.addEventListener("DOMContentLoaded", applyBoostCss);

// ---------- reveal the hidden sidebar when the mouse touches the screen edge ----------
// Only a deliberate push toward the edge counts: when the sidebar hides, the page slides under a resting mouse.
let edgeAt = 0, edgeArmedAt = 0, grabAt = 0, splitPill = false;
document.addEventListener("mousemove", (e) => {
  // The split-view grab pill is showing but the mouse is on this page: it missed the mouse leaving.
  if (splitPill) { splitPill = false; post({ t: "split_pill_away" }); }
  // The mouse left the widened split-view gap for this page: let it slim back down.
  if (cfg.split_grab && e.timeStamp - grabAt > 300) { grabAt = e.timeStamp; post({ t: "split_unhover" }); }
  // A little window's bar (edge "top") stays out while the mouse is still near the page's top.
  if (cfg.peek) { if ((cfg.edge !== "top" || e.clientY > Math.max(56, (cfg.edge_zone || 6) + 32)) && e.timeStamp - edgeAt > 400) { edgeAt = e.timeStamp; post({ t: "unpeek" }); } return; }
  if (!cfg.edge || e.timeStamp - edgeAt < 300 || performance.now() < edgeArmedAt) return;
  const hit = cfg.edge === "top" ? e.clientY <= (cfg.edge_zone || 6) && e.movementY < 0
    : cfg.edge === "left" ? e.clientX <= 2 && e.movementX < 0 : e.clientX >= innerWidth - 3 && e.movementX > 0;
  if (hit) { edgeAt = e.timeStamp; post({ t: "edge" }); }
}, { passive: true });
// The mouse leaving a little window through the page's sides or bottom puts its bar away too (up goes onto the bar).
document.documentElement.addEventListener("mouseleave", (e) => { if (cfg.peek && cfg.edge === "top" && e.clientY > 0) post({ t: "unpeek" }); });

// ---------- link gestures: middle / ⌘ / ⇧ / ⌥ clicks and Valerie's link menu ----------
const isMac = /Mac/.test(navigator.platform);
const linkAt = (e) => { const a = e.target.closest && e.target.closest("a[href]"); return a && /^https?:/.test(a.href) ? a : null; };
function gesture(e) {
  const L = cfg.links || {};
  if (e.button === 1) return L.middle_click;
  if (e.button !== 0 || (isMac && e.ctrlKey)) return null;
  const cmd = isMac ? e.metaKey : e.ctrlKey;
  const key = [cmd && "cmd", e.altKey && "option", e.shiftKey && "shift"].filter(Boolean).join("_");
  return key ? L[key + "_click"] : null;
}
function onLinkClick(e) {
  if (!e.isTrusted) return;
  const a = linkAt(e), action = a && gesture(e);
  if (!action || action === "default") return;
  e.preventDefault(); e.stopImmediatePropagation();
  post({ t: "open", url: a.href, mode: action });
}
document.addEventListener("click", onLinkClick, true);
document.addEventListener("auxclick", onLinkClick, true);
// Middle-click autoscroll / paste would otherwise start on mousedown.
document.addEventListener("mousedown", (e) => { if (e.isTrusted && e.button === 1 && linkAt(e) && (cfg.links || {}).middle_click !== "default") e.preventDefault(); }, true);

let linkMenu = null, linkMenuFor = null;
function hideLinkMenu() { if (linkMenu) { linkMenu.remove(); linkMenu = null; } }
function copyText(text, msg = "Copied link") {
  const done = () => toast(msg);
  if (navigator.clipboard && navigator.clipboard.writeText) return navigator.clipboard.writeText(text).then(done, () => legacyCopy(text, done));
  legacyCopy(text, done);
}
function legacyCopy(text, done) {
  const t = document.createElement("textarea"); t.value = text; t.style.cssText = "position:fixed;opacity:0";
  document.documentElement.appendChild(t); t.select(); try { document.execCommand("copy"); done(); } catch (_) {} t.remove();
}
document.addEventListener("contextmenu", (e) => {
  if (!e.isTrusted || e.shiftKey) return;
  // Plugins with entries for what was right-clicked: Valerie shows its own menu with them (shift-click for the system's).
  const a = linkAt(e), img = e.target.closest && e.target.closest("img"), sel = String(getSelection() || "").trim();
  const here = [a && "link", img && img.src && "image", sel && "selection", "page"].filter(Boolean);
  const plug = cfg.plugin_contexts || [];
  // A picture inside a link: Valerie's own menu too, so the picture's entries (Copy Image…) sit beside the link's.
  // (Only in tabs, the pages that menu is for: `unseen_tab` is set just for them.)
  const linkedPicture = a && img && img.src && (cfg.links || {}).context_menu && cfg.unseen_tab != null;
  if (linkedPicture || (here.some((k) => plug.includes(k)) && (here.some((k) => k !== "page" && plug.includes(k)) || !editable(e.target)))) {
    e.preventDefault(); e.stopImmediatePropagation(); hideLinkMenu();
    return post({ t: "context_menu", x: e.clientX, y: e.clientY, link: a ? a.href : null, image: img ? img.currentSrc || img.src : null, selection: sel.slice(0, 5000) || null, page: location.href });
  }
  if (!(cfg.links || {}).context_menu || !a) return;
  e.preventDefault(); e.stopImmediatePropagation();
  hideLinkMenu(); hideMenu();
  const url = a.href;
  linkMenuFor = a;
  linkMenu = document.createElement("div"); linkMenu.className = "menu";
  const items = [
    ["Open Link in New Tab", "new_tab"], ["Open Link in Background", "background_tab"], ["Open in Split View", "split"],
    ["Peek", "peek"], ["Open in Little Window", "little_window"], ["Copy Link", "copy"],
  ];
  for (const [label, mode] of items) {
    if ((cfg.hide_menu || []).includes(label)) continue;
    const d = document.createElement("div"); d.textContent = tr(label);
    d.addEventListener("mousedown", (ev) => {
      if (!ev.isTrusted || ev.button !== 0) return;
      ev.preventDefault(); hideLinkMenu();
      if (mode === "copy") copyText(url); else post({ t: "open", url, mode });
    });
    linkMenu.append(d);
  }
  ui().appendChild(linkMenu);
  const w = linkMenu.offsetWidth || 220, h = linkMenu.offsetHeight || 200;
  linkMenu.style.left = Math.min(e.clientX, innerWidth - w - 6) + "px";
  linkMenu.style.top = Math.min(e.clientY, innerHeight - h - 6) + "px";
}, true);
// Clicks inside our (closed) shadow UI only show the host element in the event path.
const inOurUi = (e) => e.composedPath && e.composedPath().some((n) => n.tagName === "VALERIE-UI");
// Only the window losing focus or a scroll that moves the link closes it: sites blur and scroll their own parts on hover (YouTube).
addEventListener("mousedown", (e) => { if (linkMenu && !inOurUi(e)) hideLinkMenu(); }, true);
addEventListener("blur", (e) => { if (linkMenu && e.target === window) hideLinkMenu(); }, true);
addEventListener("scroll", (e) => {
  const t = e.target;
  if (linkMenu && !inOurUi(e) && (t === document || t === window || !linkMenuFor || !linkMenuFor.isConnected || (t.contains && t.contains(linkMenuFor)))) hideLinkMenu();
}, true);
document.addEventListener("keydown", (e) => { if (e.key === "Escape") hideLinkMenu(); }, true);

// ---------- ⌘Z (Ctrl+Z elsewhere) brings back the last closed tab when the page and its boxes don't use it ----------
addEventListener("keydown", (e) => {
  if (!e.isTrusted || e.defaultPrevented || !(cfg.tabs && cfg.tabs.undo_close) || e.shiftKey || e.altKey || e.code !== "KeyZ") return;
  if (!(isMac ? e.metaKey && !e.ctrlKey : e.ctrlKey && !e.metaKey) || inOurUi(e) || editable(deepActive())) return;
  e.preventDefault(); run("reopen_closed_tab");
});

// ---------- ⌘T (Ctrl+T elsewhere) in a little window opens a tab in it (little_window.tabs) ----------
addEventListener("keydown", (e) => {
  if (!e.isTrusted || e.defaultPrevented || !cfg.little_tabs || e.shiftKey || e.altKey || e.code !== "KeyT") return;
  if (!(isMac ? e.metaKey && !e.ctrlKey : e.ctrlKey && !e.metaKey)) return;
  e.preventDefault(); run("new_tab");
});

// ---------- the pointer entering a page tells the sidebar to drop its hover states ----------
if (document.documentElement) document.documentElement.addEventListener("mouseenter", () => post({ t: "pointer" }));

// ---------- tell Valerie when this page gets focus (split view tracks the active pane) ----------
let focusedAt = 0;
const reportFocus = (e) => { if (!e.isTrusted || e.timeStamp - focusedAt < 200) return; focusedAt = e.timeStamp; post({ t: "focused" }); };
addEventListener("mousedown", reportFocus, true);
addEventListener("focus", reportFocus);

// ---------- media: mute and play/pause from Valerie, and what's playing for the sidebar mini player ----------
let tabMuted = false, lastMedia = null, pausedByUs = null;
document.addEventListener("play", (e) => {
  const m = e.target;
  if (!(m instanceof HTMLMediaElement)) return;
  if (tabMuted) m.muted = true;
  if (!m.muted || tabMuted) lastMedia = m;
  pausedByUs = null;
}, true);
document.addEventListener("volumechange", (e) => { if (tabMuted && e.target instanceof HTMLMediaElement && !e.target.muted) tabMuted = false; }, true);
function media(action, seconds) {
  const all = [...document.querySelectorAll("video, audio")];
  const current = () => lastMedia && lastMedia.isConnected ? lastMedia : all.find((x) => !x.paused);
  if (action === "mute") { tabMuted = !tabMuted; for (const m of all) m.muted = tabMuted; }
  else if (action === "toggle") {
    const m = current();
    if (m && m.paused) m.play().catch(() => {});
    else if (m) { pausedByUs = m; m.pause(); }
  } else if (action === "skip") {
    const m = current();
    if (m) m.currentTime = Math.max(0, Math.min(isFinite(m.duration) ? m.duration : Infinity, m.currentTime + seconds));
  } else if (action === "pause") {
    for (const m of all) if (!m.paused) { pausedByUs = m; m.pause(); }
  }
  report();
}
// "paused" only when Valerie paused it, so the mini player goes away when a video ends or you pause it on the page.
function mediaState() {
  if (!lastMedia || !lastMedia.isConnected) return null;
  return !lastMedia.paused ? "playing" : pausedByUs === lastMedia ? "paused" : null;
}

// ---------- a playing video pops out into picture-in-picture when you switch to another tab ----------
// Valerie also calls covered() when its window is covered or on another desktop, since pages there don't go hidden.
let autoPip = null;
function leftView(gone) {
  if (gone) {
    if (!(cfg.tabs && cfg.tabs.picture_in_picture_on_leave)) return;
    const v = [...document.querySelectorAll("video")].find((x) => !x.paused && !x.muted && x.readyState > 2 &&
      x.webkitSupportsPresentationMode && x.webkitSupportsPresentationMode("picture-in-picture") && x.webkitPresentationMode === "inline");
    if (v) { try { v.webkitSetPresentationMode("picture-in-picture"); autoPip = v; } catch (_) {} }
  } else if (autoPip) {
    try { if (autoPip.webkitPresentationMode === "picture-in-picture") autoPip.webkitSetPresentationMode("inline"); } catch (_) {}
    autoPip = null;
  }
}
document.addEventListener("visibilitychange", () => leftView(document.hidden));

// ---------- page metadata for the sidebar ----------
const ICON_LINKS = "link[rel~='icon'], link[rel='shortcut icon'], link[rel='apple-touch-icon']";
let liveIcon = null; // the icon link the page changed last (build status, unread count): it wins over the others
let blobIcon = ["", ""]; // a blob: icon read into a data: address, which Valerie's sidebar can show
// An icon for the other colour scheme (media="(prefers-color-scheme: dark)") gives way to one that fits now.
const iconFits = (l) => !l.media || matchMedia(l.media).matches;
// Undefined while it isn't known yet (the page's head still loading), so Valerie keeps the last icon until then.
function favicon() {
  if (liveIcon && liveIcon.isConnected && liveIcon.matches(ICON_LINKS) && liveIcon.href && iconFits(liveIcon)) return iconHref(liveIcon.href);
  const all = [...document.querySelectorAll(ICON_LINKS)], fitting = all.filter(iconFits), links = fitting.length ? fitting : all;
  if (!links.length && document.readyState === "loading") return undefined;
  const svg = links.find((l) => /svg/.test(l.type || l.href));
  const best = svg || links.sort((a, b) => (parseInt(b.sizes?.value) || 16) - (parseInt(a.sizes?.value) || 16)).find((l) => (parseInt(l.sizes?.value) || 16) <= 64) || links[0];
  return best ? iconHref(best.href) : null;
}
function iconHref(h) {
  if (!h.startsWith("blob:")) return h;
  if (blobIcon[0] !== h) {
    blobIcon = [h, ""];
    fetch(h).then((r) => r.blob()).then((b) => { const f = new FileReader(); f.onload = () => { if (blobIcon[0] === h) { blobIcon[1] = String(f.result); report(); } }; f.readAsDataURL(b); }).catch(() => {});
  }
  return blobIcon[1] || undefined;
}
// Sites change their icon to show state (GitLab and GitHub build status, Slack and Gmail unread, X's dot): follow it.
let iconTimer = 0, iconTimes = [];
function iconChanged(records) {
  const changed = [];
  for (const r of records) {
    if (r.type === "attributes") { if (r.target.matches(ICON_LINKS)) changed.push(r.target); }
    else {
      for (const n of r.addedNodes) if (n.nodeType === 1 && n.matches(ICON_LINKS)) changed.push(n);
      for (const n of r.removedNodes) if (n.nodeType === 1 && n.matches(ICON_LINKS)) changed.removed = true;
    }
  }
  if (!changed.length && !changed.removed) return;
  if (changed.length) liveIcon = changed.find((l) => /svg/.test(l.type || l.href)) || changed[changed.length - 1];
  // Right away (WebKit can hold back timers); only an animated icon (five changes in a second) waits for a timer.
  const t = Date.now(); iconTimes = iconTimes.filter((x) => t - x < 1000);
  if (iconTimes.length < 4) { iconTimes.push(t); report(); }
  else if (!iconTimer) iconTimer = setTimeout(() => { iconTimer = 0; iconTimes = [Date.now()]; report(); }, 250);
}
function watchIcons() {
  if (!(cfg.tabs && cfg.tabs.live_icons) || !document.head || watchIcons.on) return;
  watchIcons.on = true;
  new MutationObserver(iconChanged).observe(document.head, { childList: true, subtree: true, attributes: true, attributeFilter: ["href", "rel"] });
}
// ---------- "Add to Valerie" on Chrome Web Store pages (the store only offers its own button to Chrome) ----------
let storeBtn = null, storeTries = 0;
function storeAdd(b) {
  if (b.dataset.valerieBusy) return;
  const label = b.textContent; b.dataset.valerieBusy = "1"; b.textContent = tr("Adding…"); post({ t: "store_add" });
  setTimeout(() => { delete b.dataset.valerieBusy; b.textContent = label; }, 8000);
}
function storeButton() {
  if (!cfg.chrome_web_store || location.hostname !== "chromewebstore.google.com" || window.top !== window) return;
  const want = /^\/detail\/(?:[^/]+\/)?[a-p]{32}\/?$/.test(location.pathname);
  // The store's own "Add to Chrome" button (greyed out outside Chrome) becomes ours; it renders late, so look a few times.
  const theirs = want && [...document.querySelectorAll("button")].find((b) => /^\s*(Add to Chrome|Add to Valerie|Adding…)\s*$/.test(b.textContent));
  if (theirs && !theirs.dataset.valerie) {
    theirs.dataset.valerie = "1"; theirs.disabled = false; theirs.removeAttribute("disabled"); theirs.removeAttribute("aria-disabled");
    for (const n of theirs.querySelectorAll("*")) if (!n.children.length && /Add to Chrome/.test(n.textContent)) n.textContent = tr("Add to Valerie");
    if (/Add to Chrome/.test(theirs.textContent)) theirs.textContent = tr("Add to Valerie");
    theirs.addEventListener("click", (e) => { e.preventDefault(); e.stopImmediatePropagation(); storeAdd(theirs); }, true);
  }
  if (!want || theirs) { if (storeBtn) { storeBtn.remove(); storeBtn = null; } }
  else if (!storeBtn || !storeBtn.isConnected) {
    storeBtn = document.createElement("button"); storeBtn.className = "store"; storeBtn.textContent = tr("Add to Valerie");
    storeBtn.addEventListener("click", () => storeAdd(storeBtn));
    ui().appendChild(storeBtn);
  }
  if (want && !theirs && storeTries < 6) { storeTries++; setTimeout(storeButton, 700); } else if (!want || theirs) storeTries = 0;
}

// ---------- text typed here and not sent yet (tabs.keep_unfinished: such a tab isn't closed or freed by itself) ----------
const typedIn = new Set();
const unsent = () => [...typedIn].some((e) => {
  if (!e.isConnected) { typedIn.delete(e); return false; }
  const text = "value" in e ? e.value : e.textContent;
  return text.trim().length > 2 && text !== e.defaultValue;
});
document.addEventListener("input", (e) => {
  const to = e.composedPath()[0];
  if (!e.isTrusted || !to || !(to.isContentEditable || to.tagName === "TEXTAREA" || (to.tagName === "INPUT" && /^(text|email|url|tel|number)$/.test(to.type)))) return;
  const first = !typedIn.size;
  typedIn.add(to);
  if (first) setTimeout(report, 1500);
}, true);
document.addEventListener("submit", () => setTimeout(() => { typedIn.clear(); report(); }, 0), true);
document.addEventListener("focusout", () => { if (typedIn.size) setTimeout(report, 0); }, true);

let lastMeta = "";
function report() {
  storeButton();
  const m = { t: "meta", favicon: favicon(), playing: [...document.querySelectorAll("video, audio")].some((v) => !v.paused && (!v.muted || tabMuted)),
    muted: tabMuted, media: mediaState(), unsent: unsent(), url: location.href };
  const s = JSON.stringify(m); if (s !== lastMeta) { lastMeta = s; post(m); }
}
for (const fn of ["pushState", "replaceState"]) {
  const orig = history[fn];
  history[fn] = function () { const r = orig.apply(this, arguments); setTimeout(report, 0); return r; };
}
addEventListener("popstate", report); addEventListener("hashchange", report); document.addEventListener("visibilitychange", () => setTimeout(report, 0));
matchMedia("(prefers-color-scheme: dark)").addEventListener("change", report);
document.addEventListener("play", report, true); document.addEventListener("pause", report, true); document.addEventListener("volumechange", report, true);
if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", () => { report(); watchIcons(); }); else { report(); watchIcons(); }
addEventListener("load", report);

// ---------- a thin line along the top while the page loads (handy when the sidebar is hidden) ----------
// Wait 120ms before creating the Shadow DOM + bar, so fast pages (<120ms) never allocate UI DOM/styles just to tear them down.
if (cfg.pages && cfg.pages.loading_bar && document.readyState === "loading" && document.documentElement) {
  let bar = null;
  const showBar = setTimeout(() => {
    if (document.readyState !== "loading" || !document.documentElement) return;
    bar = document.createElement("div"); bar.className = "loadbar"; ui().appendChild(bar);
    requestAnimationFrame(() => requestAnimationFrame(() => { if (bar) bar.style.width = "82%"; }));
  }, 120);
  addEventListener("load", () => {
    clearTimeout(showBar);
    if (!bar) return;
    bar.style.transition = "width .2s ease-out, opacity .25s .2s"; bar.style.width = "100%"; bar.style.opacity = "0";
    setTimeout(() => bar && bar.remove(), 500);
  }, { once: true });
}

// ---------- answers to questions from Valerie (selected text, hide an element, dark mode state) ----------
function request(kind, nonce) {
  if (kind === "hide_element") return pickHide(nonce);
  let value = "";
  if (kind === "selection" || kind === "highlight") value = String(getSelection() || "").trim().slice(0, 4000);
  if (kind === "dark") value = darkOn();
  post({ t: "reply", nonce, kind, value });
}

// ---------- hide an element on this site: hover to highlight, ↑ for its parent, click to hide, Esc to stop ----------
let picking = false;
function selectorFor(el) {
  const parts = [], esc = CSS.escape;
  for (let e = el; e && e.nodeType === 1 && e !== document.documentElement && e !== document.body; e = e.parentElement) {
    if (e.id && !/\d{3,}/.test(e.id)) { parts.unshift("#" + esc(e.id)); } else {
      let p = e.tagName.toLowerCase();
      const cls = [...e.classList].filter((c) => c.length < 40 && !/\d{3,}|active|hover|open|show|visible|selected|focus/i.test(c)).slice(0, 2);
      if (cls.length) p += "." + cls.map(esc).join(".");
      const same = e.parentElement ? [...e.parentElement.children].filter((s) => s.tagName === e.tagName) : [];
      if (same.length > 1 && e.parentElement.querySelectorAll(":scope > " + p).length > 1) p += `:nth-of-type(${same.indexOf(e) + 1})`;
      parts.unshift(p);
    }
    const s = parts.join(" > ");
    try { if (document.querySelectorAll(s).length === 1) return s; } catch (_) {}
    if (parts[0].startsWith("#")) break;
  }
  return parts.join(" > ");
}
function pickHide(nonce) {
  if (picking) return;
  picking = true;
  const box = document.createElement("div"); box.className = "pick"; ui().appendChild(box);
  let cur = null, under = null;
  const show = (el) => {
    cur = el;
    if (!el) { box.style.display = "none"; return; }
    const r = el.getBoundingClientRect();
    Object.assign(box.style, { display: "block", left: r.left + "px", top: r.top + "px", width: r.width + "px", height: r.height + "px" });
  };
  const move = (e) => { const t = document.elementFromPoint(e.clientX, e.clientY); under = t; show(t && t !== document.documentElement && t !== document.body ? t : null); };
  const block = (e) => { e.preventDefault(); e.stopImmediatePropagation(); };
  const stop = () => {
    picking = false; box.remove();
    removeEventListener("mousemove", move, true); removeEventListener("keydown", key, true);
    for (const t of ["mousedown", "mouseup", "pointerdown", "pointerup"]) removeEventListener(t, block, true);
    removeEventListener("click", click, true);
  };
  const click = (e) => {
    block(e);
    if (cur) { const sel = selectorFor(cur); cur.style.setProperty("display", "none", "important"); post({ t: "reply", nonce, kind: "hide_element", value: sel }); }
    stop();
  };
  const key = (e) => {
    if (e.key === "Escape") { block(e); stop(); }
    else if (e.key === "ArrowUp" && cur && cur.parentElement && cur.parentElement !== document.body) { block(e); show(cur.parentElement); }
    else if (e.key === "ArrowDown" && under && cur && cur !== under && cur.contains(under)) { block(e); let c = under; while (c.parentElement !== cur) c = c.parentElement; show(c); }
    else if (e.key === "Enter" && cur) click(e);
  };
  addEventListener("mousemove", move, true); addEventListener("keydown", key, true); addEventListener("click", click, true);
  for (const t of ["mousedown", "mouseup", "pointerdown", "pointerup"]) addEventListener(t, block, true);
  toast("Click what to hide · ↑ picks the bigger box around it");
}

// ---------- dark mode for light websites ----------
function darkWanted() {
  if (cfg.site_dark) return cfg.site_dark === "always" ? "forced" : false;
  const d = cfg.dark || {}, site = location.hostname.replace(/^www\./, "").toLowerCase();
  if (d.sites && site in d.sites) return d.sites[site] ? "forced" : false;
  // Sites with a dark look of their own get it from the webview (pages.dark_mode); the rest are inverted only if asked.
  if ((cfg.pages || {}).dark_fallback !== "invert") return false;
  return d.mode === "always" || (d.mode === "system" && matchMedia("(prefers-color-scheme: dark)").matches) ? "auto" : false;
}
function pageLooksDark() {
  for (const el of [document.body, document.documentElement]) {
    if (!el) continue;
    const m = getComputedStyle(el).backgroundColor.match(/[\d.]+/g);
    if (!m || (m.length > 3 && +m[3] === 0)) continue;
    return (0.2126 * m[0] + 0.7152 * m[1] + 0.0722 * m[2]) / 255 < 0.45;
  }
  return false;
}
const MD_EXT = /\.(md|markdown|mdown|mkdn|mkd|mdwn)$/i;
const mdHooks = { theme: () => {}, update: () => {}, text: () => null, saved: () => {} };
let mdRequested = false;
function isMarkdownDoc() {
  if (!cfg.pages || cfg.pages.markdown === false) return false;
  const type = (document.contentType || "").toLowerCase();
  if (type === "text/markdown" || type === "text/x-markdown") return true;
  let path = location.pathname;
  try { path = decodeURIComponent(path); } catch (_) {}
  return (type === "text/plain" || (location.protocol === "file:" && type !== "text/html")) && MD_EXT.test(path);
}
function checkMarkdownDoc() {
  if (!mdRequested && isMarkdownDoc()) {
    mdRequested = true;
    post({ t: "markdown_viewer" });
  }
}
if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", checkMarkdownDoc); else checkMarkdownDoc();

let darkSkipped = false;
function applyDark() {
  const want = !isMarkdownDoc() && darkWanted();   // the Markdown viewer has its own dark look
  // "auto" leaves sites that are already dark alone (the filter doesn't change the colours this reads).
  if (want === "auto" && !darkSkipped && document.body && pageLooksDark()) darkSkipped = true;
  if (!want || (want === "auto" && darkSkipped)) return setPageStyle("__valerie_dark", "");
  if (!document.documentElement) return;
  setPageStyle("__valerie_dark", `html { filter: invert(1) hue-rotate(180deg) contrast(.92) !important; background: #fff !important; }
    img, video, picture, canvas, iframe, embed, object, svg image, [style*="background-image"] { filter: invert(1) hue-rotate(180deg) !important; }`);
}
function darkOn() { return hasPageStyle("__valerie_dark"); }
if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", applyDark); else applyDark();
// A PDF: Valerie puts its own viewer in (pages.pdf_viewer), which can mark it up.
if (document.contentType === "application/pdf" && cfg.pages && cfg.pages.pdf_viewer !== false) {
  post({ t: "pdf_viewer" });
  // Asked for too early (a tab loading in the background), it doesn't arrive: ask again once the PDF has loaded.
  addEventListener("load", () => setTimeout(() => { if (!window.__valeriePdf) post({ t: "pdf_viewer" }); }, 300));
}
matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => { darkSkipped = false; applyDark(); });

// ---------- cookie banners: click "Reject all" when we can, otherwise hide the banner ----------
// [banner, reject button] for the common consent tools; the button is clicked even while the banner is hidden.
const CMPS = [
  ["#onetrust-consent-sdk, #onetrust-banner-sdk", "#onetrust-reject-all-handler"],
  ["#CybotCookiebotDialog", "#CybotCookiebotDialogBodyButtonDecline, #CybotCookiebotDialogBodyLevelButtonLevelOptinDeclineAll"],
  ["#didomi-host, #didomi-notice", "#didomi-notice-disagree-button"],
  [".qc-cmp2-container", ".qc-cmp2-summary-buttons button[mode=secondary]"],
  [".osano-cm-window", ".osano-cm-denyAll"],
  [".cky-consent-container, .cky-overlay", ".cky-btn-reject"],
  ["#cmplz-cookiebanner-container, .cmplz-cookiebanner", ".cmplz-deny"],
  ["#iubenda-cs-banner", ".iubenda-cs-reject-btn"],
  [".klaro .cookie-notice, .klaro .cookie-modal", ".cm-btn-decline"],
  ["#truste-consent-track, #consent_blackbar", "#truste-consent-required"],
  ["#cookie-law-info-bar, .cli-modal", "#cookie_action_close_header_reject"],
  [".cc-window.cc-banner, .cc-window.cc-floating", ".cc-deny"],
  [".fc-consent-root", ".fc-cta-do-not-consent"],
  ["[data-testid='page-layout.banner']:has([data-testid=only-necessary-button])", "[data-testid=only-necessary-button]"], // Atlassian (Jira, Confluence)
  ["#usercentrics-root, #usercentrics-cmp-ui", null],
  ["#sp_message_container_0, [id^=sp_message_container]", null],
  ["#gdpr-cookie-message, #cookie-notice, #cookieConsent, #cookie-banner, .cookie-banner, #CookieBanner", null],
];
const REJECT_TEXT = /^(reject|decline|deny|refuse)( all| optional)?( cookies)?$|^(use |allow )?(only )?(strictly )?(necessary|essential|required)( cookies)?( only)?$/i;
const ACCEPT_TEXT = /^(accept|allow|agree|ok|okay|got it|i agree|i accept|i understand|understood)( all)?( cookies)?[.!]?$/i;
const BUTTONS = "button, a[role=button], [role=button], input[type=button], input[type=submit]";
const buttonText = (b) => ((b.tagName === "INPUT" ? b.value : b.textContent) || "").trim().replace(/\s+/g, " ");
// The cookie banner a button sits in: something named cookie/consent/gdpr, or the first pop-up or pinned bar around it if its words mention cookies.
function cookieBannerOf(el) {
  for (let e = el.parentElement, i = 0; e && e !== document.body && i < 12; e = e.parentElement, i++) {
    if (/cookie|consent|gdpr/i.test(e.id + " " + (typeof e.className === "string" ? e.className : ""))) return e;
    if (e.matches("dialog, [role=dialog], [role=alertdialog], [aria-modal=true]") || /fixed|sticky/.test(getComputedStyle(e).position)) {
      const t = e.textContent; return t.length < 4000 && /cookie/i.test(t) ? e : null;
    }
  }
  return null;
}
// The button the user told Valerie to click on this site's banner (privacy.offer_cookie_help).
const cookieRule = () => (cfg.cookie_buttons || {})[location.hostname.replace(/^www\./, "").toLowerCase()];
function learnedButton(rule) {
  let list = [];
  try { list = [...document.querySelectorAll(rule.selector || BUTTONS)]; } catch (_) { return null; }
  const want = (rule.text || "").toLowerCase();
  return list.find((b) => (rule.selector || buttonText(b).toLowerCase() === want) && b.getClientRects().length && cookieBannerOf(b));
}
function cookieBanners() {
  const mode = (cfg.privacy || {}).cookie_banners;
  if (!mode || mode === "off" || !document.documentElement) return;
  const rule = cookieRule();
  if (rule) { const b = document.body && learnedButton(rule); if (b) b.click(); return !!b; }
  if (!hasPageStyle("__valerie_cmp")) setPageStyle("__valerie_cmp", CMPS.map((c) => c[0]).join(",\n") + " { display: none !important; }");
  if (!document.body) return;
  // A hidden banner can leave the page unable to scroll.
  if (CMPS.some((c) => document.querySelector(c[0])))
    for (const el of [document.documentElement, document.body]) if (getComputedStyle(el).overflow === "hidden") el.style.setProperty("overflow", "auto", "important");
  if (mode !== "reject") return;
  let done = false;
  for (const [banner, btn] of CMPS) {
    if (!btn || !document.querySelector(banner)) continue;
    const b = document.querySelector(btn);
    if (b) { b.click(); done = true; }
  }
  if (!done) {
    // Unknown tools: a "Reject all" / "Only necessary" button in a cookie banner.
    const b = [...document.querySelectorAll(BUTTONS)].find((x) => REJECT_TEXT.test(buttonText(x)) && x.getClientRects().length && cookieBannerOf(x));
    if (b) { b.click(); done = true; }
  }
  return done;
}
// The user answered a cookie banner Valerie didn't: tell Valerie, which may offer to answer it the same way next time.
document.addEventListener("click", (e) => {
  const p = cfg.privacy || {};
  if (!e.isTrusted || !p.offer_cookie_help || (p.cookie_banners || "off") === "off" || cookieRule()) return;
  const b = e.target instanceof Element && e.target.closest(BUTTONS);
  const text = b && buttonText(b);
  if (!text || text.length > 40 || !(REJECT_TEXT.test(text) || ACCEPT_TEXT.test(text)) || !cookieBannerOf(b)) return;
  const id = b.getAttribute("data-testid");
  const selector = id ? `[data-testid="${CSS.escape(id)}"]` : b.id && !/\d{3}|:/.test(b.id) ? "#" + CSS.escape(b.id) : "";
  post({ t: "cookie_click", text, selector });
}, true);
function cookieOffer(text, site, nonce) {
  if (!document.documentElement) return;
  const box = document.createElement("div"); box.className = "save";
  const p = document.createElement("p"); p.textContent = tr(`Click “${text}” on ${site}'s cookie pop-up for you from now on?`);
  box.append(p);
  const button = (label, cls, msg) => {
    const b = document.createElement("button"); b.textContent = tr(label); if (cls) b.className = cls;
    b.addEventListener("click", (e) => { if (!e.isTrusted) return; promptOut(box); if (msg) post(msg); });
    box.append(b);
  };
  button("Do it for me", "primary", { t: "cookie_learn", nonce });
  button("No thanks", "", null);
  promptIn(box);
  setTimeout(() => promptOut(box), 15000);
}
// A pop-up this page opened without a click was blocked (links.block_popups).
function popupOffer(site, nonce) {
  if (!document.documentElement) return document.addEventListener("DOMContentLoaded", () => popupOffer(site, nonce), { once: true });
  const box = document.createElement("div"); box.className = "save";
  const p = document.createElement("p"); p.textContent = site ? tr(`Blocked a pop-up from ${site}`) : tr("Blocked a pop-up from this page");
  box.append(p);
  const button = (label, cls, msg) => {
    const b = document.createElement("button"); b.textContent = tr(label); if (cls) b.className = cls;
    b.addEventListener("click", (e) => { if (!e.isTrusted) return; promptOut(box); if (msg) post(msg); });
    box.append(b);
  };
  button("Open it", "primary", { t: "popup_open", nonce });
  if (site) button("Always allow", "", { t: "popup_allow", nonce });
  button("Close", "", null);
  promptIn(box);
  setTimeout(() => promptOut(box), 20000);
}
// ---------- passkeys: Valerie can't use them yet, so offer Safari (passwords.passkeys_through_safari) ----------
const PASSKEY_TEXT = /\b(pass-?keys?|security key)\b/i;
const NOT_PASSKEY_SIGN_IN = /\b(add|create|set ?up|register|learn|what|why|who|how|about|manage|remove|delete|rename|edit|without)\b/i;
const passkeyControl = (el) => {
  const text = (el.innerText || el.textContent || el.value || el.getAttribute("aria-label") || "").trim();
  return text.length <= 60 && PASSKEY_TEXT.test(text) && !NOT_PASSKEY_SIGN_IN.test(text);
};
const PASSKEY_CONTROLS = "button, [role=button], input[type=submit], input[type=button], a[href]";
document.addEventListener("click", (e) => {
  if (!e.isTrusted || !cfg.passkey_help) return;
  const el = e.composedPath().find((n) => n instanceof Element && n.matches(PASSKEY_CONTROLS));
  // A link to another site is reading about passkeys, not signing in with one.
  if (el && !(el.hostname && el.hostname !== location.hostname) && passkeyControl(el)) post({ t: "passkey_wanted", clicked: true });
}, true);
// Most sites drop their passkey button without saying so when a browser has none: notice the sign-in page itself.
{
  let told = false;
  const look = () => {
    if (told || !(cfg.passkey_help && cfg.passkey_help.note) || !document.body) return;
    const shown = (el) => el.getClientRects().length > 0;
    const field = [...document.querySelectorAll("input[type=password], input[type=email], input[autocomplete~=username], input[autocomplete~=webauthn]")].filter(shown);
    if (!field.length) return;
    if (field.some((f) => /\bwebauthn\b/i.test(f.autocomplete || f.getAttribute("autocomplete") || "")) || [...document.querySelectorAll("button, [role=button]")].some(passkeyControl)) {
      told = true;
      post({ t: "passkey_site" });
    }
  };
  const start = () => { for (const ms of [500, 2000, 5000]) setTimeout(look, ms); };
  if (document.readyState === "complete") start(); else addEventListener("load", start, { once: true });
  addEventListener("focusin", () => setTimeout(look, 300), true);
}
function passkeyOffer(site, nonce) {
  if (!document.documentElement) return;
  const box = document.createElement("div"); box.className = "save";
  const p = document.createElement("p"); p.textContent = tr(`Have a passkey for ${site}? Use it in Safari, then bring the login here`);
  box.append(p);
  const button = (label, cls, msg) => {
    const b = document.createElement("button"); b.textContent = tr(label); if (cls) b.className = cls;
    b.addEventListener("click", (e) => { if (!e.isTrusted) return; promptOut(box); if (msg) post(msg); });
    box.append(b);
  };
  button("Sign In with Safari", "primary", { t: "passkey_safari", nonce });
  button("Not now", "", null);
  promptIn(box);
  setTimeout(() => promptOut(box), 20000);
}
// Banners load late, so keep looking for a few seconds after load, then stop watching.
{
  let tries = 0, timer = 0, finished = false;
  const look = () => { timer = 0; if (!finished && (cookieBanners() || ++tries > 20)) { finished = true; cmpWatch.disconnect(); } };
  const cmpWatch = new MutationObserver((muts) => {
    if (timer) return;
    for (const m of muts) {
      for (const n of m.addedNodes) {
        if (n.nodeType === 1) { timer = setTimeout(look, 400); return; }
      }
    }
  });
  const start = () => {
    if (((cfg.privacy || {}).cookie_banners || "off") === "off") return;
    look(); if (!finished) cmpWatch.observe(document.documentElement, { childList: true, subtree: true }); setTimeout(() => cmpWatch.disconnect(), 15000);
  };
  if (document.documentElement) cookieBanners();
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start); else start();
}

// ---------- links: show where they go while hovered, and drop tracking junk before following them ----------
let pill = null, pillTimer = 0, pillFading = 0;
// Fades the pill from where it is now to `to`; fading out keeps it until removed.
function fadePill(to, ms) {
  const from = getComputedStyle(pill).opacity;
  for (const a of pill.getAnimations()) a.cancel();
  pill.animate([{ opacity: from }, { opacity: to }], { duration: ms, easing: "ease-out", fill: to ? "none" : "forwards" });
}
function hidePill() {
  if (!pill || pillFading) return;
  if (!anim("link_address")) { pill.remove(); pill = null; return; }
  fadePill(0, 100);
  pillFading = setTimeout(() => { pillFading = 0; pill.remove(); pill = null; }, 110);
}
document.addEventListener("mouseover", (e) => {
  if (!(cfg.links && cfg.links.show_url_on_hover)) return;
  const a = e.target.closest && e.target.closest("a[href]");
  clearTimeout(pillTimer);
  if (!a || !/^https?:/.test(a.href)) { if (pill) pillTimer = setTimeout(hidePill, 120); return; }
  // Back on a link while the pill fades: bring the same one back instead of making another.
  if (pillFading) { clearTimeout(pillFading); pillFading = 0; fadePill(1, 120); }
  if (!pill) {
    pill = document.createElement("div"); pill.className = "pill"; ui().appendChild(pill);
    enter(pill, "link_address", [{ opacity: 0 }, { opacity: 1 }], 120);
  }
  let text = cleanUrl(a.href); try { text = decodeURI(text); } catch (_) {}
  pill.textContent = text.replace(/^https?:\/\/(www\.)?/, "");
  pill.classList.toggle("right", e.clientX < innerWidth * 0.55 && e.clientY > innerHeight - 70);
}, { passive: true });
if (document.documentElement) document.documentElement.addEventListener("mouseleave", hidePill);
function cleanUrl(href) {
  const p = cfg.privacy || {};
  if (!p.strip_tracking || !href.includes("?")) return href;
  try {
    const u = new URL(href), hit = (k) => (p.tracking_params || []).some((t) => t.endsWith("*") ? k.toLowerCase().startsWith(t.slice(0, -1).toLowerCase()) : k.toLowerCase() === t.toLowerCase());
    const keys = [...u.searchParams.keys()].filter(hit);
    if (!keys.length) return href;
    keys.forEach((k) => u.searchParams.delete(k));
    return u.href;
  } catch (_) { return href; }
}
document.addEventListener("click", (e) => {
  const a = e.isTrusted && e.target.closest && e.target.closest("a[href]");
  if (a && /^https?:/.test(a.href)) { const c = cleanUrl(a.href); if (c !== a.href) a.href = c; }
}, true);

// ---------- ask about this page from find: a question typed into find gets answered right under it ----------
const QUESTION_START = /^(what|why|how|who|whom|when|where|which|whose|is|are|was|were|am|can|could|does|do|did|should|would|will|has|have|explain|summari[sz]e|tl;?dr|tell me|list|compare|translate|define|give me|find me)\b/i;
function isQuestion(q) {
  const a = cfg.ai || {}, t = q.trim();
  if (!a.ask_in_find || !t) return false;
  const words = t.split(/\s+/).length;
  return (t.endsWith("?") && words >= 2) || (words >= (a.find_question_words || 4) && QUESTION_START.test(t)) || words >= 9;
}
// A query of a few words that matches nothing on the page is asked instead.
function wantsAsk(q) {
  const a = cfg.ai || {}, n = a.ask_when_no_results ?? 3;
  return isQuestion(q) || (!!a.ask_in_find && n > 0 && fnd.query === q && !fnd.items.length && q.trim().split(/\s+/).length >= n);
}
// The answer appears in Valerie's own panel under the find bar: the page never sees it.
function closeAnswer() { post({ t: "answer_close" }); }
function askPage(q, label) {
  const limit = (cfg.ai || {}).page_text_limit || 60000;
  const text = (document.body ? document.body.innerText : "").slice(0, limit);
  post({ t: "page_ask", question: q, label: label || q, text, title: document.title });
}
// An AI action from Valerie: fill in what only the page knows, then ask like find does.
function askAction(label, prompt) {
  const sel = String(getSelection() || "").trim().slice(0, 4000);
  if (prompt.includes("{selection}") && !sel) return toast("Select some text first");
  askPage(prompt.split("{selection}").join(sel), label);
}

// ---------- reader view: the page's article as clean text ----------
let readerHost = null;
function articleRoot() {
  const a = document.querySelector("article");
  if (a && a.textContent.trim().length > 600) return a;
  // Otherwise the element holding the most paragraph text.
  const score = new Map();
  for (const p of document.querySelectorAll("p")) {
    const n = p.textContent.trim().length;
    if (n < 60 || !p.parentElement) continue;
    score.set(p.parentElement, (score.get(p.parentElement) || 0) + n);
    const gp = p.parentElement.parentElement;
    if (gp) score.set(gp, (score.get(gp) || 0) + n / 2);
  }
  let best = null, top = 0;
  for (const [el, s] of score) if (s > top) { top = s; best = el; }
  return top > 300 ? best : null;
}
function readerBlocks(root) {
  const out = [], SKIP = "nav, aside, footer, form, button, script, style, noscript, iframe, [aria-hidden=true], [role=navigation], [role=complementary]";
  const walk = (el) => {
    for (const c of el.children) {
      if (c.matches(SKIP) || (c.tagName !== "IMG" && !c.getClientRects().length)) continue;
      const tag = c.tagName;
      if (/^H[1-6]$/.test(tag)) out.push(["h" + Math.min(4, Math.max(2, +tag[1])), c.textContent]);
      else if (tag === "P" || tag === "BLOCKQUOTE" || tag === "PRE" || tag === "LI" || tag === "FIGCAPTION") out.push([tag.toLowerCase(), c.textContent]);
      else if (tag === "IMG") { if (c.currentSrc || c.src) out.push(["img", c.currentSrc || c.src, c.alt]); }
      else walk(c);
    }
  };
  walk(root);
  return out.filter(([k, t]) => k === "img" || (t && t.trim()));
}
function reader() {
  if (window.__valeriePdfReader) return window.__valeriePdfReader();   // a PDF in Valerie's viewer has its own reader
  if (readerHost) { readerHost.remove(); readerHost = null; return; }
  const root = articleRoot();
  if (!root) return toast("No article on this page");
  const r = cfg.reader || {}, theme = r.theme && r.theme !== "auto" ? r.theme : matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
  const dark = theme === "dark" || theme === "gray" || theme === "black", sepia = theme === "sepia";
  const bg = { dark: "#1d1c21", gray: "#4a4a50", black: "#000000" }[theme], fg = { dark: "#e6e3dc", gray: "#e7e5df", black: "#b9b5ac" }[theme];
  const host = document.createElement("valerie-reader");
  host.style.cssText = `all: initial; position: fixed; inset: 0; z-index: 2147483646; overflow: auto; outline: none; display: block;
    background: ${dark ? bg : sepia ? "#f4ecd8" : "#fbf8f2"};`;
  host.tabIndex = -1;
  const sh = host.attachShadow({ mode: "closed" }), st = document.createElement("style");
  const font = r.font === "sans" ? "-apple-system, system-ui, sans-serif" : r.font === "mono" ? "ui-monospace, Menlo, Consolas, monospace" : '"New York", "Iowan Old Style", Charter, Georgia, serif';
  st.textContent = `
    main { max-width: ${r.width || 680}px; margin: 0 auto; padding: 56px 28px 140px; font: ${r.font_size || 19}px/${r.line_height || 1.65} ${font}; color: ${dark ? fg : sepia ? "#5b4636" : "#26231f"}; }
    .site { font: 600 12px/1 -apple-system, system-ui, sans-serif; letter-spacing: .6px; text-transform: uppercase; color: ${cfg.accent || "#9d8cff"}; margin-bottom: 14px; }
    h1 { font-size: 1.9em; line-height: 1.2; margin: 0 0 1.1em; } h2 { font-size: 1.35em; margin: 1.6em 0 .5em; } h3, h4 { font-size: 1.1em; margin: 1.4em 0 .4em; }
    p, li { margin: 0 0 1em; } ul { padding-left: 1.2em; } img { max-width: 100%; height: auto; border-radius: 8px; margin: .6em 0; }
    blockquote { margin: 1em 0; padding-left: 1em; border-left: 3px solid ${cfg.accent || "#9d8cff"}; opacity: .85; }
    pre { white-space: pre-wrap; font: .8em/1.5 ui-monospace, Menlo, monospace; padding: 12px; border-radius: 8px; background: ${dark ? "#2a2930" : "#efe9de"}; }
    .figcaption { font-size: .8em; opacity: .65; }`;
  const col = document.createElement("main"), site = document.createElement("div"), h1 = document.createElement("h1");
  site.className = "site"; site.textContent = location.hostname.replace(/^www\./, "");
  h1.textContent = ((root.querySelector("h1") || document.querySelector("h1") || {}).textContent || document.title).trim();
  col.append(site, h1);
  let list = null;
  for (const [k, v, alt] of readerBlocks(root)) {
    if (k !== "li") list = null;
    if (k === "img") { const im = document.createElement("img"); im.src = v; im.alt = alt || ""; col.append(im); continue; }
    const text = v.trim();
    if (/^h\d$/.test(k) && text === h1.textContent) continue;
    if (k === "li") { if (!list) { list = document.createElement("ul"); col.append(list); } const li = document.createElement("li"); li.textContent = text; list.append(li); continue; }
    const e = document.createElement(k === "figcaption" ? "p" : k);
    if (k === "figcaption") e.className = "figcaption";
    e.textContent = text; col.append(e);
  }
  styleRoot(sh, st); sh.append(col);
  document.documentElement.append(host);
  readerHost = host; host.focus();
}
document.addEventListener("keydown", (e) => { if (readerHost && e.key === "Escape") { e.preventDefault(); e.stopPropagation(); reader(); } }, true);

// ---------- passwords: offer saved logins on focus, offer to save after submit ----------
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
const pwFields = () => (shadowLogin ? allInputs().filter((i) => i.type === "password") : [...document.querySelectorAll("input[type=password]")]).filter(visible);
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
  const row = (a, i) => ({ text: a.username || "(no username)", sub: "Valerie · " + a.vault + (i === autoIndex ? " · " + tr("fills by itself") : ""),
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
  if (!reportedForm && strongLogin(f)) { reportedForm = true; loginWatch.disconnect(); post({ t: "login_form" }); }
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
  showMenu(field, codeLogins.map((a, i) => ({ text: tr("One-time code") + " · " + (a.username || "(no username)"), sub: "Valerie · " + a.vault, msg: { t: "fill_code", index: i, nonce: codeNonce } })));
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
  if (e.isTrusted && accounts.length && !menu && f === deepActive() && loginField(f)) showAccounts(f);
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
  }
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
  const b = e.target.closest && e.target.closest("button, input[type=submit], [role=button]");
  if (b && pwFields().some((p) => p.value)) captureCredential(b.form || document);
}, true);
document.addEventListener("keydown", (e) => {
  const t = deepTarget(e);
  if (e.key === "Enter" && t instanceof HTMLInputElement && t.type === "password" && t.value) captureCredential(t.form || document);
}, true);
let offered = null;
// An agent handed the user this page ("ask_user"): its note, a box to answer, and Done to give the page back.
let helpBox = null;
function helpBar(who, note, nonce, choices) {
  helpBarClose();
  const box = document.createElement("div"); box.className = "save help";
  const h = document.createElement("p"); h.textContent = tr(who + " needs you"); h.className = "who";
  const p = document.createElement("p"); p.textContent = note;
  const input = document.createElement("textarea"); input.placeholder = tr("Anything to tell it? (optional)"); input.rows = 2;
  const row = document.createElement("div");
  const send = (gave_up, choice) => { promptOut(box); helpBox = null; post({ t: "help_done", nonce, note: input.value, gave_up, choice }); };
  const button = (label, cls, gave_up, choice) => {
    const b = document.createElement("button"); b.textContent = choice || tr(label); if (cls) b.className = cls;
    b.addEventListener("click", (e) => { if (e.isTrusted) send(gave_up, choice); }); row.append(b);
  };
  // The agent's own choices take Done's place; the first is the main one.
  if (choices && choices.length) for (let i = 0; i < choices.length; i++) button("", i ? "" : "primary", false, String(choices[i]));
  else button("Done", "primary", false);
  button("I can't", "", true);
  input.addEventListener("keydown", (e) => { if (e.isTrusted && e.key === "Enter" && (e.metaKey || e.ctrlKey)) send(false); e.stopPropagation(); });
  box.append(h, p, input, row);
  helpBox = box; promptIn(box);
}
function helpBarClose() { if (helpBox) promptOut(helpBox); helpBox = null; }

function offerSave(host, username, nonce, vaults, update) {
  // Windows can get here before the new page has any HTML to show this on.
  if (!document.documentElement) return document.addEventListener("DOMContentLoaded", () => offerSave(host, username, nonce, vaults, update), { once: true });
  if (offered === nonce) return;
  offered = nonce;
  const box = document.createElement("div"); box.className = "save";
  const p = document.createElement("p"); p.textContent = tr((update ? "Update saved password" : "Save password") + (username ? " for " + username : "") + " on " + host + "?");
  box.append(p);
  const button = (label, cls, msg) => {
    const b = document.createElement("button"); b.textContent = tr(label); if (cls) b.className = cls;
    b.addEventListener("click", (e) => { if (!e.isTrusted) return; promptOut(box); if (msg) post(msg); });
    box.append(b);
  };
  button(update ? "Update" : "Save", "primary", { t: "save_password", nonce, vault: vaults[0] });
  vaults.slice(1).forEach((v) => button("Save to " + v, "", { t: "save_password", nonce, vault: v }));
  button("Never", "", { t: "never_password", nonce });
  button("Not now", "", { t: "dismiss_password", nonce });
  promptIn(box);
  setTimeout(() => promptOut(box), (cfg.save_prompt_seconds || 30) * 1000);
}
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
watchLogin();
document.addEventListener("visibilitychange", watchLogin);
// A new page in this tab: a login that just landed here can now show its "Save password?" (see `page_ready`).
queueMicrotask(() => post({ t: "page_ready" }));

// ---------- plugin scripts: `valerie.run(title)` and `valerie.call(tool, args)` ----------
// Each plugin's script is handed a key in the code Valerie runs (pages can't read that), and its messages go out
// through natives captured before the page's own scripts ran, so the page can't borrow a plugin's powers.
const PromiseCtor = Promise, randomFill = crypto.getRandomValues.bind(crypto), pluginWaits = new Map();
// The message is put together from strings: JSON.stringify would call a page's Object.prototype.toJSON with the
// whole message (key included); on plain strings it never looks one up.
function pluginSend(fields, args) {
  let s = '{"key":' + stringify(fields.key);
  for (const k of ["t", "plugin", "id", "tool", "title", "text"]) if (fields[k] != null) s += ',"' + k + '":' + stringify(String(fields[k]));
  s += ',"args":' + (args === undefined ? "{}" : toJson(args));
  try { (ipcPost || ((m) => window.ipc.postMessage(m)))(s + "}"); } catch (_) {}
}
// For logs only, so it stops early: following every property of `console.log(window)` never ends and freezes the page
// (Google's sign-in logs window right before it closes). Windows and DOM nodes are only named.
const LogSeen = WeakSet;
function logValue(v, depth, seen, left) {
  if (v === null || v === undefined) return "null";
  const t = typeof v;
  if (t === "string" || t === "number" || t === "boolean") return stringify(v);
  if (t !== "object") return "null";
  if (depth > 6 || left.n-- <= 0) return '"…"';
  if (seen.has(v)) return '"[circular]"';
  seen.add(v);
  if (v.window === v || typeof v.nodeType === "number") return stringify("[" + (v.window === v ? "window" : String(v.nodeName)) + "]");
  if (isArray(v)) {
    let s = "[";
    for (let i = 0; i < v.length; i++) { if (left.n <= 0) return s + (i ? "," : "") + '"…"]'; s += (i ? "," : "") + logValue(v[i], depth + 1, seen, left); }
    return s + "]";
  }
  let s = "{", first = true;
  for (const k of keysOf(v)) {
    if (left.n <= 0) return s + (first ? "" : ",") + '"…":"…"}';
    if (v[k] === undefined || typeof v[k] === "function") continue;
    s += (first ? "" : ",") + stringify(String(k)) + ":" + logValue(v[k], depth + 1, seen, left); first = false;
  }
  return s + "}";
}
function logText(v) {
  if (v instanceof Error) return String(v.stack || v.message || v);
  if (typeof v === "string") return v;
  try { return logValue(v, 0, new LogSeen(), { n: 300 }); } catch (_) { try { return String(v); } catch (_) { return "[unprintable]"; } }
}
function pluginApi(plugin, key) {
  plugin = String(plugin); key = String(key);
  const id = () => { const a = new Uint32Array(4); randomFill(a); return a[0] + "-" + a[1] + "-" + a[2] + "-" + a[3]; };
  return Object.freeze({
    call: (tool, args) => new PromiseCtor((resolve, reject) => {
      const n = id(); pluginWaits.set(n, [resolve, reject]);
      pluginSend({ t: "plugin_call", plugin, key, id: n, tool }, args || {});
    }),
    run: (title) => pluginSend({ t: "plugin_run", plugin, key, title }),
    // Goes into Valerie's log as [plugin:<name>], where the AI that made the plugin reads it (read_logs).
    log: (...parts) => pluginSend({ t: "plugin_log", plugin, key, text: parts.map(logText).join(" ").slice(0, 2000) }),
  });
}
// Load-time scripts run once per page, even if Valerie hears about the load twice (a page rebuilt while loading).
const ranHere = new Set();
function once(key) { if (ranHere.has(key)) return false; ranHere.add(key); return true; }
function pluginReply(n, ok, value) {
  const w = pluginWaits.get(n); if (!w) return;
  pluginWaits.delete(n); if (ok) w[0](value); else w[1](new Error(String(value)));
}

// ---------- recording what the user does, for an agent to repeat (record_steps) ----------
// Only the person's own clicks and typing (isTrusted), named the way agents' click and type find controls. Passwords and
// card numbers are never kept: their steps say so instead.
let recording = null;
function recLabel(e) {
  const t = (s) => String(s || "").trim().replace(/\s+/g, " ").slice(0, 80);
  return t(e.getAttribute("aria-label")) || (e.labels && e.labels[0] && t(e.labels[0].innerText)) || t(e.placeholder)
    || (/^(INPUT|TEXTAREA|SELECT)$/.test(e.tagName) ? "" : t(e.innerText)) || t(e.title) || t(e.getAttribute("name")) || t(e.value);
}
function recSelector(e) {
  const parts = [];
  for (let n = e; n && n.nodeType === 1 && parts.length < 4; n = n.parentElement) {
    if (n.id && !/\d/.test(n.id)) { parts.unshift("#" + CSS.escape(n.id)); break; }
    const tid = n.getAttribute("data-testid"), name = n.getAttribute("name");
    if (tid) { parts.unshift(n.tagName.toLowerCase() + '[data-testid="' + CSS.escape(tid) + '"]'); break; }
    let s = n.tagName.toLowerCase() + (name ? '[name="' + CSS.escape(name) + '"]' : "");
    const same = n.parentElement ? [...n.parentElement.children].filter((c) => c.tagName === n.tagName) : [];
    if (!name && same.length > 1) s += ":nth-of-type(" + (same.indexOf(n) + 1) + ")";
    parts.unshift(s);
  }
  return parts.join(" > ");
}
function recStep(step) { if (recording) post({ t: "rec_step", step: { ...step, url: location.href } }); }
function recClick(ev) {
  if (!ev.isTrusted) return;
  const e = ev.target && ev.target.closest && ev.target.closest('a[href],button,input,select,textarea,summary,label,[role],[onclick],[tabindex]');
  if (!e || /^(text|email|search|url|tel|password|number)$/.test(e.type || "") || e.tagName === "TEXTAREA" || e.tagName === "SELECT") return;
  recStep({ kind: "click", text: recLabel(e), selector: recSelector(e), tag: e.tagName.toLowerCase() });
}
function recChange(ev) {
  const e = ev.target;
  if (!ev.isTrusted || !e || !/^(INPUT|TEXTAREA|SELECT)$/.test(e.tagName) || /^(checkbox|radio|submit|button)$/.test(e.type || "")) return;
  const secret = e.type === "password" || /cc-|one-time-code/.test(e.getAttribute("autocomplete") || "");
  recStep({ kind: "type", field: recLabel(e), selector: recSelector(e), text: secret ? null : e.tagName === "SELECT" ? (e.selectedOptions[0] ? e.selectedOptions[0].text.trim() : e.value) : e.value, secret });
}
function recKey(ev) { if (ev.isTrusted && ev.key === "Enter" && ev.target && /^(INPUT|TEXTAREA)$/.test(ev.target.tagName) && ev.target.tagName !== "TEXTAREA") recStep({ kind: "key", key: "Enter", field: recLabel(ev.target) }); }
function record(on) {
  if (!!on === !!recording) return;
  if (on) { recording = true; addEventListener("click", recClick, true); addEventListener("change", recChange, true); addEventListener("keydown", recKey, true); }
  else { recording = null; removeEventListener("click", recClick, true); removeEventListener("change", recChange, true); removeEventListener("keydown", recKey, true); }
}

Object.defineProperty(window, "__valerie", {
  value: Object.freeze({
    record,
    api: pluginApi, pluginReply, once,
    closeFind, media, reader, request, askAction,
    notificationPermission: (s) => notifyHooks.permission(s), notificationClicked: (id) => notifyHooks.clicked(id), locationFix: (r) => locationHooks.fix(r), keyed: () => kbArm(true), ask: (q) => { openFind(q); askPage(q); },
    configure: (c) => { if (c.edge && !cfg.edge) edgeArmedAt = performance.now() + 700; cfg = withSite(c); applyBoostCss(); applyDark(); applyUserCss(); mdHooks.theme(); }, splitPill: (on) => { splitPill = !!on; }, shown: () => { if (releaseHeld) releaseHeld(true); }, covered: (on) => leftView(!!on), toast, find: openFind, findStep, hints: startHints, keepHints, prepHints, endHints,
    nextKey,
    accounts: (list, nonce, auto, remember) => {
      accounts = list; fillNonce = nonce; autoIndex = Number.isInteger(auto) ? auto : -1; remembers = !!remember;
      if (autoIndex >= 0) autoFill();
      const f = deepActive(); if (loginField(f) && !(autoIndex >= 0 && f.value)) showAccounts(f);
    },
    codes: (list, nonce) => { codeLogins = list; codeNonce = nonce; const f = deepActive(); if (codeField(f)) showCodes(f); },
    fillCode,
    fill, offerSave, cookieOffer, popupOffer, passkeyOffer,
    consoleLines: () => consoleKept.slice(),
    timerFrames,
    network: (o) => {
      const had = net.bodies, was = net.on;
      if (!was && CFG.network_log === "when_asked") { try { sessionStorage.setItem("valerie-net-log", "1"); } catch (_) {} startNetwork(true); }
      return { on: net.on, started_now: net.on && !was, had_bodies: had, requests: networkRows(o) };
    },
    helpBar, helpBarClose,
    markdownUpdate: (text) => mdHooks.update(String(text)),
    markdownText: () => mdHooks.text(),
    markdownSaved: (err) => mdHooks.saved(err),
    _runMd: (fn) => fn(() => cfg, post, tr, darkWanted, isMarkdownDoc, mdHooks),
  }),
  writable: false, configurable: false,
});
