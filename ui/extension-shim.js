// Put first in the background and own pages of Chrome Web Store extensions (src/chrome_store.rs, `prepare`): Chrome
// behaviour WebKit's extension engine lacks. Ideas from Search's ExtensionShims.swift (github.com/driceroland/Search, MIT).
(() => {
  const root = typeof globalThis !== "undefined" ? globalThis : self;
  if (root.__valerieShim) return;
  Object.defineProperty(root, "__valerieShim", { value: true });

  // Bitwarden's bundled TypeScript uses these as class keys before anything else runs.
  for (const name of ["dispose", "asyncDispose"]) {
    if (Symbol[name] === undefined) Object.defineProperty(Symbol, name, { value: Symbol.for("Symbol." + name) });
  }

  // extensions.log_page_problems: say in Valerie's log why a popup, page or the background doesn't work. Sent to Valerie
  // (`ask("log")`, below); where that can't go, thrown from a timer so WebKit's list of extension errors gets it.
  if ("__VALERIE_LOG_PAGES__" === "true") {
    let left = 30;
    const where = typeof document !== "undefined" ? location.pathname + location.hash : "background";
    const report = (what) => {
      if (left-- <= 0) return;
      const text = "Valerie: " + where + ": " + what;
      const thrown = () => setTimeout(() => { throw new Error(text); });
      try { ask("log", { text }).catch(thrown); } catch (_) { thrown(); } // `ask` isn't set up until this script ends
    };
    const said = (a) => a.map((x) => {
      if (x && x.stack) return x + " at " + x.stack.split("\n")[0];
      if (x && typeof x === "object" && (x.message || x.name)) return (x.name || "Error") + ": " + x.message;
      if (x && typeof x === "object") { try { const j = JSON.stringify(x); if (j !== "{}") return j; } catch (_) {} return Object.prototype.toString.call(x); }
      return String(x);
    }).join(" ");
    addEventListener("error", (e) => {
      const t = e.target;
      if (t && t !== root && (t.src || t.href)) report("couldn't load " + (t.src || t.href));
      else if ((e.error || e.message) && !String(e.message || "").includes("Valerie: ")) report("error: " + said([e.error || e.message]));
    }, true);
    addEventListener("unhandledrejection", (e) => report("a promise failed: " + said([e.reason])));
    // Extensions log their own failures with console.error (Bitwarden's LogService does) and carry on.
    const error = console.error;
    console.error = function (...a) { report("console.error: " + said(a)); return error.apply(this, a); };
    if (typeof document !== "undefined") setTimeout(() => {
      const b = document.body;
      if (!b || (!b.innerText.trim() && b.querySelector("#loading, [class*=spin], [class*=loading]"))) report("still on its loading screen after 15 seconds");
    }, 15000);
  }

  // WebKit makes a fresh `chrome.x` object once nothing holds the old one, losing what was added to it, so every object
  // given something here is kept alive.
  const kept = [];
  Object.defineProperty(root, "__valerieKept", { value: kept });
  const add = (obj, key, value) => {
    if (!obj || obj[key] !== undefined) return;
    try { Object.defineProperty(obj, key, { value, configurable: true, enumerable: true }); kept.push(obj); } catch (_) {}
  };
  const spaces = [root.chrome, root.browser].filter((a, i, all) => a && all.indexOf(a) === i);
  kept.push(...spaces);

  // Older WebKit lacks scripting.ExecutionWorld; Bitwarden reads it on every autofill injection and gives up without it.
  for (const api of spaces) add(api.scripting, "ExecutionWorld", Object.freeze({ ISOLATED: "ISOLATED", MAIN: "MAIN" }));

  // Chrome APIs WebKit's engine lacks, done by Valerie (src/ext_more.rs). The request goes out as chrome.tabs.create of
  // a valerie.invalid address; Valerie opens nothing and puts its answer in the error that comes back.
  const api = spaces[0];
  const create = api && api.tabs && typeof api.tabs.create === "function" ? api.tabs.create.bind(api.tabs) : null;
  const manifest = (() => { try { return api.runtime.getManifest() || {}; } catch (_) { return {}; } })();
  const wants = new Set(manifest.permissions || []);
  const pageURL = (p) => { try { return api.runtime.getURL(p); } catch (_) { return p; } };
  // An older Valerie running this newer shim opens the address as a real tab: close it and stop asking.
  let unanswered = false;
  const opened = (tab) => {
    unanswered = true;
    try { if (tab && tab.id !== undefined) api.tabs.remove(tab.id); } catch (_) {}
    throw new Error("Valerie can't do that here");
  };
  const ask = (what, args) => {
    if (!create || unanswered) return Promise.reject(new Error("Valerie can't do that here"));
    const url = "https://valerie.invalid/" + what + "?q=" + encodeURIComponent(JSON.stringify(args || {}));
    const answer = (e) => {
      const m = /VALERIE_REPLY:([\s\S]*):VALERIE_END/.exec((e && e.message) || "");
      const r = m ? JSON.parse(m[1]) : {};
      if (r.error) throw new Error(r.error);
      return r;
    };
    try { return Promise.resolve(create({ url, active: false })).then(opened, answer); } catch (e) { return Promise.reject(e); }
  };
  // Chrome's style: a callback as the last argument, or a promise without one.
  const both = (p, cb) => {
    if (typeof cb !== "function") return p;
    p.then(cb, (e) => { setTimeout(() => { throw e; }); cb(); });
  };
  const event = (watch) => {
    const fns = new Set();
    return {
      addListener: (f) => { fns.add(f); if (watch) watch(); },
      removeListener: (f) => { fns.delete(f); },
      hasListener: (f) => fns.has(f),
      hasListeners: () => fns.size > 0,
      fire: (...a) => fns.forEach((f) => { try { f(...a); } catch (e) { setTimeout(() => { throw e; }); } }),
    };
  };

  if (create && wants.has("idle")) {
    let interval = 60, last = null, timer = null;
    const period = () => Math.min(Math.max(10000, interval * 250), 30000);
    const stopIdle = () => { if (timer) { clearInterval(timer); timer = null; } };
    const startIdle = () => {
      if (timer || !onStateChanged.hasListeners()) return;
      timer = setInterval(() => {
        if (!onStateChanged.hasListeners()) { stopIdle(); return; }
        ask("idle", { threshold: interval }).then((r) => { if (last && r.state !== last) onStateChanged.fire(r.state); last = r.state; }, () => {});
      }, period());
    };
    const onStateChanged = event(startIdle);
    const origRemove = onStateChanged.removeListener;
    onStateChanged.removeListener = (f) => { origRemove(f); if (!onStateChanged.hasListeners()) stopIdle(); };
    const idle = {
      IdleState: Object.freeze({ ACTIVE: "active", IDLE: "idle", LOCKED: "locked" }),
      queryState: (threshold, cb) => both(ask("idle", { threshold }).then((r) => r.state), cb),
      setDetectionInterval: (s) => {
        interval = Math.max(15, Number(s) || 60);
        if (timer) { stopIdle(); startIdle(); }
      },
      getAutoLockDelay: (cb) => both(Promise.resolve(0), cb),
      onStateChanged,
    };
    for (const a of spaces) add(a, "idle", idle);
  }

  if (create && wants.has("notifications")) {
    const open = new Map();
    let made = 0;
    const onClosed = event();
    const close = (id, byUser) => { if (open.delete(id)) { onClosed.fire(id, byUser); return true; } return false; };
    const notifications = {
      TemplateType: Object.freeze({ BASIC: "basic", IMAGE: "image", LIST: "list", PROGRESS: "progress" }),
      PermissionLevel: Object.freeze({ GRANTED: "granted", DENIED: "denied" }),
      create(id, options, cb) {
        if (typeof id !== "string") { cb = options; options = id; id = ""; }
        id = id || "valerie-" + ++made;
        options = options || {};
        open.set(id, options);
        setTimeout(() => close(id, false), 8000);
        return both(ask("notify", { title: options.title || "", message: options.message || "" }).then(() => id), cb);
      },
      update: (id, options, cb) => both(Promise.resolve(open.has(id) && !!open.set(id, Object.assign(open.get(id), options))), cb),
      clear: (id, cb) => both(Promise.resolve(close(id, false)), cb),
      getAll: (cb) => both(Promise.resolve(Object.fromEntries([...open.keys()].map((k) => [k, true]))), cb),
      getPermissionLevel: (cb) => both(Promise.resolve("granted"), cb),
      onClicked: event(), onButtonClicked: event(), onClosed, onPermissionLevelChanged: event(), onShowSettings: event(),
    };
    for (const a of spaces) add(a, "notifications", notifications);
  }

  if (create && wants.has("offscreen")) {
    const reasons = ["TESTING", "AUDIO_PLAYBACK", "IFRAME_SCRIPTING", "DOM_SCRAPING", "BLOBS", "DOM_PARSER", "USER_MEDIA", "DISPLAY_MEDIA",
      "WEB_RTC", "CLIPBOARD", "LOCAL_STORAGE", "WORKERS", "BATTERY_STATUS", "MATCH_MEDIA", "GEOLOCATION"];
    const offscreen = {
      Reason: Object.freeze(Object.fromEntries(reasons.map((r) => [r, r]))),
      createDocument: (p, cb) => both(ask("offscreen_open", { url: pageURL((p && p.url) || "") }).then(() => undefined), cb),
      closeDocument: (cb) => both(ask("offscreen_close").then(() => undefined), cb),
      hasDocument: (cb) => both(ask("offscreen_has").then((r) => !!r.open), cb),
    };
    for (const a of spaces) add(a, "offscreen", offscreen);
  }

  if (create && wants.has("sidePanel")) {
    const panel = { path: (manifest.side_panel && manifest.side_panel.default_path) || "", enabled: true };
    const behavior = { openPanelOnActionClick: false };
    const sidePanel = {
      open: (_o, cb) => both(panel.path && panel.enabled !== false
        ? ask("side_panel_open", { url: pageURL(panel.path) }).then(() => undefined)
        : Promise.reject(new Error("No active side panel.")), cb),
      close: (_o, cb) => both(ask("side_panel_close").then(() => undefined), cb),
      setOptions: (o, cb) => { Object.assign(panel, o || {}); return both(Promise.resolve(), cb); },
      getOptions: (_o, cb) => both(Promise.resolve(Object.assign({}, panel)), cb),
      setPanelBehavior: (b, cb) => { Object.assign(behavior, b || {}); return both(Promise.resolve(), cb); },
      getPanelBehavior: (cb) => both(Promise.resolve(Object.assign({}, behavior)), cb),
      onOpened: event(), onClosed: event(),
    };
    for (const a of spaces) add(a, "sidePanel", sidePanel);
    try { api.action.onClicked.addListener(() => { if (behavior.openPanelOnActionClick) sidePanel.open({}); }); } catch (_) {}
  }

  // HTTP sign-in (webRequestAuthProvider): WebKit never fires webRequest.onAuthRequired. When a site asks for a name and
  // password, Valerie asks here first, through a hidden page of the extension (src/ext_more.rs, `sign_in`).
  if (create && wants.has("webRequestAuthProvider")) {
    if (typeof document !== "undefined") {
      if (location.pathname === "/valerie-sign-in.html") root.__valerieSignIn = (d) => api.runtime.sendMessage({ __valerieSignIn: d });
    } else if (api.webRequest) {
      // WebKit's own onAuthRequired can't be replaced (its properties win), but its methods can.
      const fns = new Map();
      const ev = api.webRequest.onAuthRequired;
      const methods = {
        addListener: (f, _filter, extra) => { fns.set(f, extra || []); },
        removeListener: (f) => { fns.delete(f); },
        hasListener: (f) => fns.has(f),
        hasListeners: () => fns.size > 0,
      };
      if (ev) {
        for (const k in methods) { try { Object.defineProperty(ev, k, { value: methods[k], configurable: true }); } catch (_) {} }
        kept.push(api.webRequest, ev);
      }
      let made = 0;
      api.runtime.onMessage.addListener((m, _sender, reply) => {
        if (!m || !m.__valerieSignIn) return;
        const answer = (tabs) => {
          // The tab asking: the one at that address, else the one you're on.
          const tab = (tabs || []).find((t) => t.url === m.__valerieSignIn.url) || (tabs || []).find((t) => t.active) || (tabs || [])[0];
          const details = Object.assign({ requestId: "valerie-" + ++made, method: "GET", frameId: 0, parentFrameId: -1, type: "main_frame",
            timeStamp: Date.now(), isProxy: false, statusCode: 401, tabId: tab ? tab.id : -1 }, m.__valerieSignIn);
          const tries = [...fns].map(([f, extra]) => new Promise((resolve) => {
            try {
              if (extra.includes("asyncBlocking")) f(details, resolve);
              else Promise.resolve(f(details)).then(resolve, () => resolve({}));
            } catch (_) { resolve({}); }
          }));
          const found = Promise.all(tries).then((all) => all.find((r) => r && r.authCredentials) || {});
          Promise.race([found, new Promise((r) => setTimeout(() => r({}), 5000))]).then(reply);
        };
        Promise.resolve(api.tabs.query({})).then(answer, () => answer([]));
        return true;
      });
    }
  }

  // The clipboard through Valerie: WebKit asks before every read, and a page out of sight (an offscreen document)
  // can't write to it at all.
  const clip = root.navigator && root.navigator.clipboard;
  if (create && clip) {
    if (wants.has("clipboardRead")) {
      clip.readText = () => ask("clipboard_read").then((r) => r.text || "");
    }
    if (wants.has("clipboardWrite")) {
      const write = clip.writeText && clip.writeText.bind(clip);
      clip.writeText = (text) => (write ? write(text) : Promise.reject(new Error("no clipboard"))).catch(() => ask("clipboard_write", { text: String(text) }).then(() => undefined));
    }
  }

  // WebKit gives the background worker the user agent of the last web page, Safari's. A Chrome build that sees it
  // takes its Safari path: Bitwarden's then asks a Safari app for an answer thousands of times a second and never starts.
  const nav = root.navigator;
  if (nav && !/ Chrome\//.test(nav.userAgent)) {
    const ua = nav.userAgent.replace(/ Version\/[\d.]+.*$/, "").replace(/ Safari\/[\d.]+$/, "") + " Chrome/__VALERIE_CHROME__ Safari/537.36";
    const proto = Object.getPrototypeOf(nav);
    const major = "__VALERIE_CHROME__".split(".")[0];
    const brands = [{ brand: "Chromium", version: major }, { brand: "Google Chrome", version: major }, { brand: "Not.A/Brand", version: "99" }];
    const low = { brands, mobile: false, platform: "macOS" };
    const high = { architecture: "arm", bitness: "64", model: "", platformVersion: "15.0.0", wow64: false, uaFullVersion: "__VALERIE_CHROME__",
      fullVersionList: brands.map((b) => ({ brand: b.brand, version: b.version === major ? "__VALERIE_CHROME__" : b.version + ".0.0.0" })) };
    const data = Object.assign({}, low, {
      getHighEntropyValues: (hints) => Promise.resolve(Object.assign({}, low, ...(Array.isArray(hints) ? hints : []).filter((h) => h in high).map((h) => ({ [h]: high[h] })))),
      toJSON: () => low,
    });
    try {
      Object.defineProperty(proto, "userAgent", { get: () => ua, configurable: true });
      Object.defineProperty(proto, "appVersion", { get: () => ua.replace(/^Mozilla\//, ""), configurable: true });
      Object.defineProperty(proto, "vendor", { get: () => "Google Inc.", configurable: true });
      if (!("userAgentData" in nav)) Object.defineProperty(proto, "userAgentData", { get: () => data, configurable: true });
    } catch (_) {}
  }
})();
