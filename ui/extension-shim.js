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

  // extensions.log_page_problems: say in Valerie's log why a popup or page doesn't come up. Uncaught errors already reach
  // the log through WebKit's list of extension errors, so these are thrown from a timer to get there too.
  if ("__VALERIE_LOG_PAGES__" === "true" && typeof document !== "undefined") {
    let left = 20;
    const report = (what) => left-- > 0 && setTimeout(() => { throw new Error("Valerie: " + location.pathname + location.hash + ": " + what); });
    addEventListener("error", (e) => {
      const t = e.target;
      if (t && t !== root && (t.src || t.href)) report("couldn't load " + (t.src || t.href));
    }, true);
    addEventListener("unhandledrejection", (e) => {
      const r = e.reason;
      report("a promise failed: " + (r && r.stack ? r + " at " + r.stack.split("\n")[0] : String(r)));
    });
    setTimeout(() => {
      const b = document.body;
      if (!b || (!b.innerText.trim() && b.querySelector("#loading, [class*=spin], [class*=loading]"))) report("still on its loading screen after 15 seconds");
    }, 15000);
  }

  // Older WebKit lacks scripting.ExecutionWorld; Bitwarden reads it on every autofill injection and gives up without it.
  // WebKit makes a fresh scripting object once nothing holds the old one, so the patched one is kept alive here.
  const kept = [];
  for (const api of [root.chrome, root.browser]) {
    const s = api && api.scripting;
    if (s && !s.ExecutionWorld) {
      try { Object.defineProperty(s, "ExecutionWorld", { value: Object.freeze({ ISOLATED: "ISOLATED", MAIN: "MAIN" }) }); kept.push(api, s); } catch (_) {}
    }
  }
  if (kept.length) Object.defineProperty(root, "__valerieKept", { value: kept });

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
