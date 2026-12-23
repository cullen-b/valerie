// Runs in a page's own world before its scripts, only on sites that the ad-blocking lists name (src/blocking.rs wraps it and
// hands it PLAN). Written from the public description of the filter syntax, not from any other blocker's code.
// It knows nothing about Valerie: no keys, no messages. Whatever a page does to it stays in that page.
const { css, steps, scripts } = PLAN;
const define = Object.defineProperty, describe = Object.getOwnPropertyDescriptor, own = (o, k) => Object.prototype.hasOwnProperty.call(o, k);
const isObject = (v) => v !== null && (typeof v === "object" || typeof v === "function");
const later = (f) => (document.readyState === "loading" ? document.addEventListener("DOMContentLoaded", f, { once: true }) : f());

// "/x/i" is a regular expression, anything else a piece of text; "!" in front turns the answer round.
function matcher(s, invert = true) {
  s = s || "";
  const not = invert && s[0] === "!";
  if (not) s = s.slice(1);
  let test;
  const re = /^\/(.+)\/([a-z]*)$/s.exec(s);
  if (re) { try { const r = new RegExp(re[1], re[2].replace(/[gy]/g, "")); test = (t) => r.test(t); } catch (_) { return () => false; } }
  else test = (t) => s === "" || s === "*" || String(t).includes(s);
  return (t) => test(t) !== not;
}

// Replaces a function with one that asks `f(call, this, arguments)` first. A proxy still looks like the original.
function wrap(owner, name, f) {
  try {
    const original = owner[name];
    if (typeof original !== "function") return;
    owner[name] = new Proxy(original, { apply: (target, self, args) => f(() => Reflect.apply(target, self, args), self, args) });
  } catch (_) {}
}

// ---------- Scriptlets ----------
const TOKEN = "vf" + Math.random().toString(36).slice(2);
function abort() { throw new ReferenceError(TOKEN); }
addEventListener("error", (e) => { if (e.message && e.message.includes(TOKEN)) { e.preventDefault(); e.stopImmediatePropagation(); } }, true);

// Watches "a.b.c" on window, also before a, b or c exist: `trap(owner, key)` puts the final property in place.
function onChain(chain, trap, owner = window) {
  const dot = chain.indexOf(".");
  if (dot < 0) return trap(owner, chain);
  const key = chain.slice(0, dot), rest = chain.slice(dot + 1);
  let value = owner[key];
  if (isObject(value)) return onChain(rest, trap, value);
  const was = describe(owner, key);
  if (was && !was.configurable) return;
  const seen = new WeakSet();
  define(owner, key, {
    configurable: true, enumerable: true,
    get: () => (was && was.get ? was.get.call(owner) : value),
    set(v) {
      if (was && was.set) was.set.call(owner, v);
      value = v;
      if (isObject(v) && !seen.has(v)) { seen.add(v); try { onChain(rest, trap, v); } catch (_) {} }
    },
  });
}

// Runs `check` whenever a property is read or written, and otherwise leaves it as it was.
function watch(chain, check) {
  onChain(chain, (owner, key) => {
    const was = describe(owner, key);
    if (was && !was.configurable) return;
    let value = owner[key];
    define(owner, key, {
      configurable: true, enumerable: !was || was.enumerable,
      get() { check(false); return was && was.get ? was.get.call(this) : value; },
      set(v) { check(true); if (was && was.set) was.set.call(this, v); else value = v; },
    });
  });
}

const CONSTANTS = {
  undefined: () => undefined, null: () => null, true: () => true, false: () => false, "": () => "", emptyStr: () => "", "''": () => "",
  yes: () => "yes", no: () => "no", on: () => "on", off: () => "off", emptyArr: () => [], "[]": () => [], emptyObj: () => ({}), "{}": () => ({}),
  noopFunc: () => function () {}, trueFunc: () => () => true, falseFunc: () => () => false, throwFunc: () => () => { throw ""; },
  noopCallbackFunc: () => () => function () {}, noopPromiseResolve: () => () => Promise.resolve(new Response()), noopPromiseReject: () => () => Promise.reject(),
};
function constant(s) {
  if (own(CONSTANTS, s)) return { value: CONSTANTS[s]() };
  return /^-?\d+(\.\d+)?$/.test(s) && Math.abs(s) <= 32767 ? { value: Number(s) } : null;
}

function setConstant(chain, raw) {
  const c = constant(raw);
  if (!c) return;
  onChain(chain, (owner, key) => {
    const was = describe(owner, key), now = owner[key];
    if (was && !was.configurable) { if (was.writable) owner[key] = c.value; return; }
    // Something of another kind is most likely something else with the same name.
    if (now != null && c.value != null && typeof now !== typeof c.value) return;
    define(owner, key, { configurable: true, enumerable: true, get: () => c.value, set() {} });
  });
}

// "a.b.[].c": every element of a list; "[-]" and "{-}" take out the elements that hold the rest of the path; "*" any key.
function walk(node, path, i, remove) {
  if (!isObject(node)) return false;
  const key = path[i], last = i === path.length - 1;
  if (key === "[-]" || key === "{-}") {
    let hit = false;
    for (const k of Object.keys(node).reverse()) {
      if (!last && !walk(node[k], path, i + 1, false)) continue;
      hit = true;
      if (remove) Array.isArray(node) ? node.splice(k, 1) : delete node[k];
    }
    return hit;
  }
  if (key === "[]" || key === "{}" || key === "*") {
    let hit = false;
    for (const k of Object.keys(node)) {
      if (last) { hit = true; if (remove) delete node[k]; } else if (walk(node[k], path, i + 1, remove)) { hit = true; if (!remove) return true; }
    }
    return hit;
  }
  if (!own(node, key)) return false;
  if (last) { if (remove) delete node[key]; return true; }
  return walk(node[key], path, i + 1, remove);
}
const paths = (s) => (s || "").split(/\s+/).filter(Boolean).map((p) => p.split("."));
function pruner(what, needed) {
  const out = paths(what), need = paths(needed);
  return (o) => { try { if (isObject(o) && need.every((p) => walk(o, p, 0, false))) for (const p of out) walk(o, p, 0, true); } catch (_) {} return o; };
}

// "url:x method:POST" (a bare word is the address): whether a request fits all of it.
function requestTest(s) {
  const parts = (s || "").match(/(?:\w+:)?\/(?:\\.|[^/\\])+\/[a-z]*(?=\s|$)|\S+/g) || [];
  const tests = parts.map((p) => {
    const named = /^(url|method|mode|credentials|body|headers|referrer|cache|redirect|integrity|keepalive|type):(?!\/\/)(.*)$/s.exec(p);
    return { key: named ? named[1] : "url", fits: matcher(named ? named[2] : p) };
  });
  return (request) => tests.every((t) => t.fits(request[t.key] === undefined ? "" : String(request[t.key])));
}
function fetchRequest(args) {
  const [a, b] = args, r = a instanceof Request ? a : {};
  return { method: "GET", ...Object.fromEntries(["method", "mode", "credentials", "referrer", "cache"].map((k) => [k, r[k]]).filter((x) => x[1])), ...(b || {}), url: a instanceof Request ? a.url : String(a) };
}
// What a blocked request answers with.
function fakeBody(s) {
  const size = /^length:(\d+)(?:-(\d+))?$/.exec(s || "");
  if (size) return "x".repeat(Math.min(500000, Number(size[1])));
  return { true: Math.random().toString(36).slice(2, 12), emptyObj: "{}", emptyArr: "[]", emptyStr: "" }[s] || "";
}

// After "name, a, b": pairs of an option and its value.
const extras = (args, from) => { const o = {}; for (let i = from; i + 1 < args.length; i += 2) if (args[i]) o[args[i]] = args[i + 1]; return o; };

function onXhr(fits, { send, answer }) {
  const about = new WeakMap(), proto = XMLHttpRequest.prototype;
  wrap(proto, "open", (go, x, [method, url]) => { about.set(x, { method, url: String(url) }); return go(); });
  if (send) wrap(proto, "send", (go, x) => { const r = about.get(x); return r && fits(r) ? send(x, r) : go(); });
  if (answer) for (const key of ["response", "responseText"]) {
    const was = describe(proto, key), done = new WeakMap();
    define(proto, key, { ...was, get() {
      const v = was.get.call(this), r = about.get(this);
      if (!r || this.readyState !== 4 || !fits(r)) return v;
      const had = done.get(this);
      if (had && had.raw === v) return had.out;
      const out = answer(v);
      done.set(this, { raw: v, out });
      return out;
    } });
  }
}
function pruneText(v, prune) {
  if (isObject(v)) return Object.getPrototypeOf(v) === Object.prototype || Array.isArray(v) ? prune(v) : v;
  if (typeof v !== "string") return v;
  try { return JSON.stringify(prune(JSON.parse(v))); } catch (_) { return v; }
}

function timer(name, needle, delay) {
  const fits = matcher(needle);
  if (!needle && !delay) return;
  const not = (delay || "")[0] === "!", at = delay ? Number(not ? delay.slice(1) : delay) : NaN;
  wrap(window, name, (go, _, args) => {
    const hit = fits(String(args[0])) && (Number.isNaN(at) || (Math.floor(Number(args[1]) || 0) === at) !== not);
    if (hit) args[0] = function () {};
    return go();
  });
}
function hurry(name, needle, delay, factor) {
  const fits = matcher(needle), at = delay === "*" ? null : Number(delay) || 1000;
  const by = Math.min(50, Math.max(0.001, Number(factor) || 0.05));
  wrap(window, name, (go, _, args) => { if ((at === null || Number(args[1]) === at) && fits(String(args[0]))) args[1] *= by; return go(); });
}

// Calls `f(node)` for every matching node now and as the page adds more; until the page is loaded, or for good.
function eachNode(f, stay) {
  const look = (n) => { try { f(n); } catch (_) {} };
  const o = new MutationObserver((list) => { for (const m of list) for (const n of m.addedNodes) { look(n); if (n.firstChild) { const w = document.createTreeWalker(n, 5); while (w.nextNode()) look(w.currentNode); } } });
  o.observe(document, { childList: true, subtree: true });
  if (document.documentElement) { const w = document.createTreeWalker(document.documentElement, 5); while (w.nextNode()) look(w.currentNode); }
  if (!stay) addEventListener("load", () => setTimeout(() => o.disconnect(), 0), { once: true });
}
let policy;
function setText(node, text) {
  if (node.nodeName === "SCRIPT" && window.trustedTypes) {
    try { policy = policy || trustedTypes.createPolicy(TOKEN, { createScript: (s) => s }); text = policy.createScript(text); } catch (_) {}
  }
  node.textContent = text;
}
const nodeTest = (name) => { const m = matcher(name.toLowerCase(), false), re = name[0] === "/"; return (n) => (re ? m(n.nodeName.toLowerCase()) : n.nodeName.toLowerCase() === name.toLowerCase()); };

// Does something to every match of a selector, now and whenever the page changes ("stay") or only once it's loaded.
function keepDoing(selector, when, f) {
  const run = () => { try { document.querySelectorAll(selector).forEach(f); } catch (_) {} };
  if (/\bcomplete\b/.test(when || "")) return document.readyState === "complete" ? run() : addEventListener("load", run, { once: true });
  later(() => { run(); if (/\bstay\b/.test(when || "")) onChange(run); });
}
const store = (area) => (key, raw) => {
  try {
    if (raw === "$remove$") return window[area].removeItem(key);
    const c = constant(raw);
    if (c) window[area].setItem(key, isObject(c.value) ? JSON.stringify(c.value) : String(c.value));
  } catch (_) {}
};

const SCRIPTLETS = {
  "set-constant": setConstant,
  "abort-on-property-read": (chain) => watch(chain, (write) => { if (!write) abort(); }),
  "abort-on-property-write": (chain) => watch(chain, (write) => { if (write) abort(); }),
  "abort-current-script": (chain, needle, context) => {
    const text = matcher(needle), src = context ? matcher(context) : null;
    watch(chain, () => {
      const s = document.currentScript;
      if (!(s instanceof HTMLScriptElement) || (src && !src(s.src))) return;
      if (!needle || text(s.textContent || "")) abort();
    });
  },
  "abort-on-stack-trace": (chain, needle) => {
    const fits = matcher(needle);
    watch(chain, () => { if (fits(new Error().stack || "")) abort(); });
  },
  "json-prune": (what, needed) => {
    const prune = pruner(what, needed);
    wrap(JSON, "parse", (go) => prune(go()));
    wrap(Response.prototype, "json", (go) => go().then(prune));
  },
  "json-prune-fetch-response": (...args) => {
    const prune = pruner(args[0], args[1]), fits = requestTest(extras(args, 3).propsToMatch || extras(args, 2).propsToMatch);
    wrap(window, "fetch", (go, _, a) => {
      let hit = false;
      try { hit = fits(fetchRequest(a)); } catch (_) {}
      return !hit ? go() : go().then((r) => r.clone().text().then((t) => {
        const out = new Response(pruneText(t, prune), { status: r.status, statusText: r.statusText, headers: r.headers });
        for (const k of ["url", "type", "redirected"]) define(out, k, { value: r[k] });
        return out;
      }).catch(() => r));
    });
  },
  "json-prune-xhr-response": (...args) => {
    const prune = pruner(args[0], args[1]), fits = requestTest(extras(args, 3).propsToMatch || extras(args, 2).propsToMatch);
    onXhr(fits, { answer: (v) => pruneText(v, prune) });
  },
  "prevent-fetch": (what, body) => {
    if (!what) return;
    const fits = requestTest(what);
    wrap(window, "fetch", (go, _, args) => {
      let r;
      try { r = fetchRequest(args); if (!fits(r)) return go(); } catch (_) { return go(); }
      const out = new Response(fakeBody(body), { status: 200, statusText: "OK" });
      define(out, "url", { value: r.url });
      return Promise.resolve(out);
    });
  },
  "prevent-xhr": (what, body) => {
    if (!what) return;
    onXhr(requestTest(what), { send(x, r) {
      const text = fakeBody(body), json = x.responseType === "json";
      const say = { readyState: 4, status: 200, statusText: "OK", responseURL: r.url, responseText: text, response: json ? (() => { try { return JSON.parse(text); } catch (_) { return null; } })() : x.responseType && x.responseType !== "text" ? null : text };
      setTimeout(() => {
        for (const k in say) define(x, k, { configurable: true, value: say[k] });
        for (const e of ["readystatechange", "load", "loadend"]) x.dispatchEvent(e === "readystatechange" ? new Event(e) : new ProgressEvent(e));
      }, 1);
    } });
  },
  "no-setTimeout-if": (needle, delay) => timer("setTimeout", needle, delay),
  "no-setInterval-if": (needle, delay) => timer("setInterval", needle, delay),
  "no-requestAnimationFrame-if": (needle) => timer("requestAnimationFrame", needle),
  "adjust-setTimeout": (needle, delay, by) => hurry("setTimeout", needle, delay, by),
  "adjust-setInterval": (needle, delay, by) => hurry("setInterval", needle, delay, by),
  "prevent-addEventListener": (type, needle) => {
    if (!type && !needle) return;
    const name = matcher(type), code = matcher(needle);
    wrap(EventTarget.prototype, "addEventListener", (go, _, [t, f]) => {
      let text = "";
      try { text = typeof f === "function" ? String(f) : f && f.handleEvent ? String(f.handleEvent) : String(f); } catch (_) {}
      return name(String(t)) && code(text) ? undefined : go();
    });
  },
  "prevent-window-open": (needle, second) => {
    // The older way of writing it: "0" or "1" first, then the text.
    const old = needle === "0" || needle === "1";
    const fits = matcher(old ? second : needle), want = !(old && needle === "0" && second);
    wrap(window, "open", (go, _, args) => (fits(String(args[0] || "")) === want ? null : go()));
  },
  noeval: () => wrap(window, "eval", () => undefined),
  "noeval-if": (needle) => {
    // eval through a proxy runs in the global scope; only take it over where a list says so.
    const fits = matcher(needle);
    wrap(window, "eval", (go, _, args) => (fits(String(args[0])) ? undefined : go()));
  },
  nowebrtc: () => {
    for (const name of ["RTCPeerConnection", "webkitRTCPeerConnection"]) {
      if (!window[name]) continue;
      const Fake = function () {};
      Fake.prototype = { close() {}, createDataChannel() {}, createOffer() {}, setRemoteDescription() {}, addEventListener() {}, toString: () => "[object RTCPeerConnection]" };
      window[name] = Fake;
    }
  },
  "remove-attr": (names, selector, when) => {
    const list = names.split(/\s*\|\s*/).filter(Boolean);
    keepDoing(selector || list.map((n) => `[${CSS.escape(n)}]`).join(","), when, (e) => list.forEach((n) => e.removeAttribute(n)));
  },
  "remove-class": (names, selector, when) => {
    const list = names.split(/\s*\|\s*/).filter(Boolean);
    keepDoing(selector || list.map((n) => "." + CSS.escape(n)).join(","), when, (e) => e.classList.remove(...list));
  },
  "set-attr": (selector, name, raw) => {
    const c = constant(raw);
    if (c && !/^on/i.test(name)) keepDoing(selector, "stay", (e) => { if (e.getAttribute(name) !== String(c.value)) e.setAttribute(name, String(c.value)); });
  },
  "remove-node-text": (name, needle, ...more) => {
    const is = nodeTest(name), fits = matcher(needle, false);
    eachNode((n) => { if (is(n) && fits(n.textContent || "")) setText(n, ""); }, extras(more, 0).stay);
  },
  "replace-node-text": (name, pattern, by, ...more) => {
    const o = extras(more, 0), is = nodeTest(name), when = matcher(o.condition, false), re = /^\/(.+)\/([a-z]*)$/s.exec(pattern);
    const find = re ? new RegExp(re[1], re[2]) : pattern;
    eachNode((n) => {
      const text = n.textContent || "";
      if (!is(n) || !when(text)) return;
      const out = text.replace(find, re ? by || "" : () => by || "");
      if (out !== text) setText(n, out);
    }, o.stay);
  },
  "set-cookie": (name, raw, path) => {
    if (!/^(true|false|yes|no|y|n|ok|on|off|accept(ed)?|reject(ed)?|allow(ed)?|den(y|ied)|necessary|required|essential|nonessential|checked|unchecked|hidden|hide|dismissed?|closed?|enabled?|disabled?|\d{1,5}|t|f|)$/i.test(raw || "")) return;
    const c = `${encodeURIComponent(name)}=${raw || ""}; path=${path === "none" ? "" : path || "/"}`;
    if (!document.cookie.split(/;\s*/).includes(`${name}=${raw}`)) document.cookie = c;
  },
  "remove-cookie": (needle) => {
    const fits = matcher(needle, false);
    const run = () => {
      for (const c of document.cookie.split(";")) {
        const name = c.split("=")[0].trim();
        if (!name || !fits(name)) continue;
        const host = location.hostname, up = host.split(".").slice(-2).join(".");
        for (const d of ["", `; domain=${host}`, `; domain=.${host}`, `; domain=.${up}`]) for (const p of ["", "; path=/"]) document.cookie = `${name}=; expires=Thu, 01 Jan 1970 00:00:00 GMT${d}${p}`;
      }
    };
    run();
    addEventListener("beforeunload", run);
  },
  "set-local-storage-item": store("localStorage"),
  "set-session-storage-item": store("sessionStorage"),
  "href-sanitizer": (selector, source = "text") => keepDoing(selector, "stay", (a) => {
    let to = "";
    if (source === "text") to = (a.textContent.match(/https?:\/\/\S+/) || [""])[0];
    else if (/^\[.+\]$/.test(source)) to = a.getAttribute(source.slice(1, -1)) || "";
    else if (source[0] === "?") { try { to = new URL(a.href).searchParams.get(source.slice(1).split(/[?\s]/)[0]) || ""; } catch (_) {} }
    if (/^https?:\/\/[^\s…]+$/.test(to) && a.href !== to) a.href = to;
  }),
  "prevent-refresh": (seconds) => later(() => {
    const m = document.querySelector('meta[http-equiv="refresh" i][content]');
    if (m) setTimeout(() => window.stop(), Math.max(0, Number(seconds) || parseFloat(m.content) || 0) * 1000 - 100);
  }),
};

// ---------- Hiding that CSS can't say ----------
let changes = [], waiting = false;
function onChange(f) {
  if (!changes.length) new MutationObserver(() => {
    if (waiting) return;
    waiting = true;
    // Once per frame at most, and not at all in a tab that isn't showing.
    requestAnimationFrame(() => { waiting = false; changes.forEach((c) => c()); });
  }).observe(document, { childList: true, subtree: true, attributes: true, attributeFilter: ["class", "id", "style"] });
  changes.push(f);
}
const styled = (e, what, pseudo) => {
  const i = what.indexOf(":"), fits = matcher(what.slice(i + 1).trim(), false), value = getComputedStyle(e, pseudo)[what.slice(0, i).trim().replace(/-./g, (c) => c[1].toUpperCase())];
  return value !== undefined && (what.slice(i + 1).trim()[0] === "/" ? fits(value) : value === what.slice(i + 1).trim());
};
const TESTS = {
  "has-text": (a) => { const m = matcher(a, false); return (e) => m(e.textContent || ""); },
  "min-text-length": (a) => (e) => (e.textContent || "").length >= Number(a),
  "matches-css": (a) => (e) => styled(e, a),
  "matches-css-before": (a) => (e) => styled(e, a, "::before"),
  "matches-css-after": (a) => (e) => styled(e, a, "::after"),
  "matches-path": (a) => { const m = matcher(a); return () => m(location.pathname + location.search); },
  "matches-attr": (a) => {
    const m = /^"?([^"=]+?)"?(?:="?(.*?)"?)?$/s.exec(a) || [], name = matcher(m[1], false), value = matcher(m[2], false), exact = m[1] && m[1][0] !== "/";
    return (e) => [...e.attributes].some((x) => (exact ? x.name === m[1] : name(x.name)) && value(x.value));
  },
};
// [{Css: ".a"}, {Do: ["has-text", "x"]}, {Inside: [true, […]]}] → a function from elements to elements.
function chain(list) {
  const run = list.map((step) => {
    if (step.Css !== undefined) {
      const s = step.Css, scoped = /^[>+~]/.test(s) ? ":scope " + s : s;
      return (from, first) => (first ? [...document.querySelectorAll(s)] : /^[>+~\s]/.test(s) ? from.flatMap((e) => [...e.querySelectorAll(scoped)]) : from.filter((e) => e.matches(s)));
    }
    if (step.Inside) {
      const [want, inner] = step.Inside;
      if (inner[0].Css === undefined) { const test = chain(inner); return (from) => from.filter((e) => (test([e], false).length > 0) === want); }
      const s = inner[0].Css, rest = chain(inner.slice(1)), scoped = /^[>+~]/.test(s) ? ":scope " + s : s;
      return (from) => from.filter((e) => (want ? rest([...e.querySelectorAll(scoped)], false).length > 0 : !(e.matches(s) && rest([e], false).length > 0)));
    }
    const [name, arg] = step.Do;
    if (name === "upward") {
      const n = Number(arg);
      return (from) => from.map((e) => { if (!n) return e.parentElement && e.parentElement.closest(arg); for (let i = 0; i < n && e; i++) e = e.parentElement; return e; }).filter(Boolean);
    }
    if (name === "xpath") return (from, first) => (first ? [document] : from).flatMap((e) => {
      const r = document.evaluate(arg, e, null, XPathResult.ORDERED_NODE_SNAPSHOT_TYPE, null), out = [];
      for (let i = 0; i < r.snapshotLength; i++) if (r.snapshotItem(i).nodeType === 1) out.push(r.snapshotItem(i));
      return out;
    });
    const test = TESTS[name](arg);
    return (from, first) => (first ? [...document.querySelectorAll("*")] : from).filter(test);
  });
  return (from, first = true) => { let got = from; run.forEach((f, i) => { if (i === 0 || got.length) got = f(got, first && i === 0); }); return [...new Set(got)]; };
}
const ACTS = {
  hide: (e) => e.style.setProperty("display", "none", "important"),
  remove: (e) => e.remove(),
  style: (e, a) => { for (const d of a.split(";")) { const m = /^\s*([\w-]+)\s*:\s*(.*?)\s*(!important)?\s*$/.exec(d); if (m) e.style.setProperty(m[1], m[2], m[3] ? "important" : ""); } },
  "remove-attr": (e, a) => { const m = matcher(a, false); for (const x of [...e.attributes]) if (a[0] === "/" ? m(x.name) : x.name === a) e.removeAttribute(x.name); },
  "remove-class": (e, a) => e.classList.remove(a),
};

function addCss(text) {
  // Not a <style>: a page's content policy could refuse it, and pages sometimes clear their head.
  try { const sheet = new CSSStyleSheet(); sheet.replaceSync(text); document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet]; } catch (_) {}
}

if (css) addCss(css);
for (const [name, args] of scripts) { try { if (own(SCRIPTLETS, name)) SCRIPTLETS[name](...args); } catch (_) {} }
if (steps.length) {
  const rules = steps.flatMap(([list, act, arg]) => { try { return [{ find: chain(list), act: ACTS[act], arg }]; } catch (_) { return []; } });
  const run = () => { for (const r of rules) try { r.find([]).forEach((e) => r.act(e, r.arg)); } catch (_) {} };
  later(() => { run(); onChange(run); });
}
