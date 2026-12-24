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
  // A listener on one of WebKit's own events; it refuses ones that are added after the background script has started.
  const listen = (ev, f) => { try { ev.addListener(f); } catch (_) {} };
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

  // webNavigation events that WebKit lacks. An extension that listens to one of them at the top of its background script
  // stops right there (1Password, Vimium), so they're worked out from what WebKit does say.
  if (wants.has("webNavigation") && api.webNavigation && api.tabs) {
    const seen = new Map(); // tab -> { url, at }: the last address that WebKit said is a page load
    const known = new Map(); // tab -> its last address
    const bare = (u) => String(u || "").split("#")[0];
    let watching = false;
    const watch = () => {
      if (watching) return;
      watching = true;
      const load = (d) => { if (d && d.frameId === 0) { seen.set(d.tabId, { url: d.url, at: Date.now() }); known.set(d.tabId, d.url); } };
      listen(api.webNavigation.onBeforeNavigate, load);
      listen(api.webNavigation.onCommitted, load);
      try { api.tabs.query({}, (tabs) => (tabs || []).forEach((t) => { if (t.url && !known.has(t.id)) known.set(t.id, t.url); })); } catch (_) {}
      listen(api.tabs.onUpdated, (tabId, change) => {
        const url = change && change.url;
        // A load may be told right after the address: wait for it.
        if (url) setTimeout(() => {
          const was = known.get(tabId), load = seen.get(tabId);
          known.set(tabId, url);
          if (was === url || !was || (load && load.url === url && Date.now() - load.at < 3000)) return;
          const details = { tabId, url, frameId: 0, parentFrameId: -1, processId: 0, documentLifecycle: "active", frameType: "outermost_frame", timeStamp: Date.now(), transitionType: "link", transitionQualifiers: [] };
          (bare(was) === bare(url) && was !== url ? more.onReferenceFragmentUpdated : more.onHistoryStateUpdated).fire(details);
        }, 150);
      });
      listen(api.tabs.onRemoved, (tabId) => { seen.delete(tabId); known.delete(tabId); });
      listen(api.tabs.onCreated, (t) => {
        if (t && t.openerTabId !== undefined) more.onCreatedNavigationTarget.fire({ sourceTabId: t.openerTabId, sourceFrameId: 0, sourceProcessId: 0, tabId: t.id, url: t.pendingUrl || t.url || "", timeStamp: Date.now() });
      });
    };
    const more = { onHistoryStateUpdated: event(watch), onReferenceFragmentUpdated: event(watch), onCreatedNavigationTarget: event(watch), onTabReplaced: event() };
    for (const a of spaces) for (const k in more) add(a.webNavigation, k, more[k]);
  }

  // WebKit says that some cookie changed but not which one, and extensions that read the details fail (Grammarly): find
  // out what changed. WebKit's event can't be replaced, but its methods can.
  const cookieEvent = api && api.cookies && api.cookies.onChanged;
  if (cookieEvent && typeof cookieEvent.addListener === "function") {
    const native = cookieEvent.addListener.bind(cookieEvent);
    const name = (c) => [c.storeId, c.domain, c.path, c.name].join("\n");
    let before = null, timer = null, started = false;
    const all = () => Promise.resolve(api.cookies.getAll({})).then((list) => new Map((list || []).map((c) => [name(c), c])));
    const changed = event(() => {
      if (started) return;
      started = true;
      all().then((now) => { before = before || now; }, () => {});
      try { native((details) => {
        if (details && details.cookie) return changed.fire(details);
        // Pages set cookies in bursts.
        timer = timer || setTimeout(() => {
          all().then((now) => {
            const was = before;
            before = now;
            if (was) {
              for (const [k, c] of was) if (!now.has(k)) changed.fire({ removed: true, cause: "explicit", cookie: c });
              for (const [k, c] of now) { const old = was.get(k); if (!old || old.value !== c.value || old.expirationDate !== c.expirationDate) changed.fire({ removed: false, cause: "explicit", cookie: c }); }
            }
          }, () => {}).then(() => { timer = null; });
        }, 500);
      }); } catch (_) {}
    });
    for (const k of ["addListener", "removeListener", "hasListener", "hasListeners"]) try { Object.defineProperty(cookieEvent, k, { value: changed[k], configurable: true }); } catch (_) {}
    kept.push(api.cookies, cookieEvent);
  }

  // Chrome takes site patterns with a port (http://localhost:3000/*) and WebKit refuses them: its patterns cover every port.
  const allowed = api && api.permissions;
  if (allowed) {
    for (const k of ["contains", "request", "remove"]) {
      const native = typeof allowed[k] === "function" ? allowed[k].bind(allowed) : null;
      const plain = (p) => p && Array.isArray(p.origins) ? Object.assign({}, p, { origins: p.origins.map((o) => String(o).replace(/^([a-z*]+:\/\/[^/:]+):[\d*]+(?=\/)/i, "$1")) }) : p;
      if (native) try { Object.defineProperty(allowed, k, { value: (p, ...more) => native(plain(p), ...more), configurable: true }); } catch (_) {}
    }
    kept.push(allowed);
  }

  // Settings that a company's Mac hands an extension: there are none here.
  const nothing = (value) => (...a) => both(Promise.resolve(value()), a.find((x) => typeof x === "function"));
  for (const a of spaces) if (a.storage) add(a.storage, "managed", { get: nothing(() => ({})), getBytesInUse: nothing(() => 0), onChanged: event() });

  // Chrome-only features that extensions expect to find because their manifest names them. They answer as a Chrome with
  // nothing in it would, so the rest of the extension starts; Valerie says when it's added that these don't work here.
  const quiet = (name, methods, events, more) => {
    if (!wants.has(name)) return;
    const o = Object.assign({}, more);
    for (const k in methods) o[k] = nothing(methods[k]);
    for (const k of events) o[k] = event();
    for (const a of spaces) add(a, name, o);
  };
  const list = () => [];
  quiet("history", { search: list, getVisits: list, addUrl: () => undefined, deleteUrl: () => undefined }, ["onVisited", "onVisitRemoved"]);
  quiet("bookmarks", { getTree: list, get: list, getChildren: list, getRecent: list, getSubTree: list, search: list }, ["onCreated", "onRemoved", "onChanged", "onMoved", "onChildrenReordered", "onImportBegan", "onImportEnded"]);
  quiet("sessions", { getRecentlyClosed: list, getDevices: list }, ["onChanged"], { MAX_SESSION_RESULTS: 25 });
  quiet("topSites", { get: list }, []);
  const self = () => ({ id: api.runtime.id, name: manifest.name, shortName: manifest.short_name || manifest.name, description: manifest.description || "", version: manifest.version,
    enabled: true, mayDisable: true, installType: "normal", type: "extension", isApp: false, offlineEnabled: false, optionsUrl: "", permissions: [...wants], hostPermissions: manifest.host_permissions || [] });
  if (!wants.has("management")) for (const a of spaces) add(a, "management", { getSelf: nothing(self) }); // needs no permission in Chrome
  quiet("management", { getSelf: self, getAll: () => [self()], get: self }, ["onInstalled", "onUninstalled", "onEnabled", "onDisabled"]);
  if (wants.has("privacy")) {
    // Chrome's own password saving and autofill, which a password manager turns off: they aren't here to begin with.
    const setting = (v) => { let value = v; const onChange = event(); return { get: nothing(() => ({ value, levelOfControl: "controllable_by_this_extension" })), onChange, clear: nothing(() => { value = v; }),
      set: (d, cb) => { value = d && d.value; return both(Promise.resolve(), cb); } }; };
    const group = (names) => Object.fromEntries(names.map((n) => [n, setting(false)]));
    const privacy = { services: group(["passwordSavingEnabled", "autofillEnabled", "autofillAddressEnabled", "autofillCreditCardEnabled", "searchSuggestEnabled", "translationServiceEnabled", "spellingServiceEnabled", "safeBrowsingEnabled", "alternateErrorPagesEnabled"]),
      network: group(["networkPredictionEnabled", "webRTCIPHandlingPolicy"]), websites: group(["thirdPartyCookiesAllowed", "hyperlinkAuditingEnabled", "referrersEnabled", "doNotTrackEnabled"]) };
    for (const a of spaces) add(a, "privacy", privacy);
  }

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
