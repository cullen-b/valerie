// YouTube without ads: the ad breaks are taken out of what the player is told about a video, before it reads it, on the
// first page and on every video opened after it. Runs in YouTube's own world before its scripts (src/blocking.rs wraps it).
// Every step gives back what it was given when it doesn't understand it, so a change at YouTube brings ads back, not a
// broken player. It never touches the speed or the picture-in-picture window.
if (location.hostname !== "tv.youtube.com") (() => {
  const isObject = (v) => v !== null && typeof v === "object";
  function cleanPlayer(p) {
    if (!isObject(p)) return;
    for (const k of ["adPlacements", "adSlots", "playerAds", "adBreakHeartbeatParams"]) if (k in p) delete p[k];
    // The "ad blockers aren't allowed" message comes the same way.
    const m = isObject(p.auxiliaryUi) && p.auxiliaryUi.messageRenderers;
    if (isObject(m)) for (const k of Object.keys(m)) if (/enforcement/i.test(k)) delete m[k];
  }
  const adShort = (e) => { const r = e && e.command && e.command.reelWatchEndpoint; return !!(r && r.adClientParams && r.adClientParams.isAd); };
  function clean(o) {
    try {
      if (!isObject(o)) return o;
      // One answer may hold several: [{playerResponse}, {response}].
      for (const part of Array.isArray(o) ? o.slice(0, 8) : [o]) {
        if (!isObject(part)) continue;
        cleanPlayer(part);
        cleanPlayer(part.playerResponse);
        for (const list of [part, part.reelWatchSequenceResponse]) {
          if (isObject(list) && Array.isArray(list.entries) && list.entries.some(adShort)) list.entries = list.entries.filter((e) => !adShort(e));
        }
      }
    } catch (_) {}
    return o;
  }
  const wrap = (owner, name, f) => { const original = owner[name]; owner[name] = new Proxy(original, { apply: (target, self, args) => f(Reflect.apply(target, self, args)) }); };
  try { wrap(JSON, "parse", clean); } catch (_) {}
  try { wrap(Response.prototype, "json", (answer) => answer.then(clean)); } catch (_) {}
  // The first video is written into the page itself.
  try {
    let first = window.ytInitialPlayerResponse;
    Object.defineProperty(window, "ytInitialPlayerResponse", { configurable: true, enumerable: true, get: () => first, set(v) { first = clean(v); } });
  } catch (_) {}

  // Promoted tiles, and the box that says ad blockers aren't allowed.
  try {
    const sheet = new CSSStyleSheet();
    const rules = [
      "ytd-ad-slot-renderer", "ytd-in-feed-ad-layout-renderer", "ytd-display-ad-renderer", "ytd-promoted-video-renderer", "ytd-promoted-sparkles-web-renderer",
      "ytd-companion-slot-renderer", "ytd-action-companion-ad-renderer", "ytd-player-legacy-desktop-watch-ads-renderer", "#masthead-ad", "#player-ads", "ad-slot-renderer",
      "ytm-promoted-sparkles-web-renderer", "ytm-companion-slot", 'ytd-engagement-panel-section-list-renderer[target-id="engagement-panel-ads"]',
      "ytd-rich-item-renderer:has(> #content > ytd-ad-slot-renderer)", "ytd-rich-section-renderer:has(ytd-ad-slot-renderer)",
      "tp-yt-paper-dialog:has(ytd-enforcement-message-view-model)", "body:has(ytd-enforcement-message-view-model) tp-yt-iron-overlay-backdrop",
      ".ytp-ad-overlay-container", ".ytp-featured-product",
    ];
    for (const r of rules) try { sheet.insertRule(`${r}{display:none!important}`); } catch (_) {}
    document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
  } catch (_) {}

  // An ad that got through anyway: go to its end. Only when the video in the player isn't the one asked for, so a video
  // that has the ad inside it is left to play.
  const skip = (player) => {
    try {
      if (!player.classList.contains("ad-showing")) return;
      const video = player.querySelector("video"), button = player.querySelector(".ytp-skip-ad-button, .ytp-ad-skip-button, .ytp-ad-skip-button-modern");
      if (button) button.click();
      const wanted = player.getDuration ? player.getDuration() : 0;
      if (video && wanted > 0 && Number.isFinite(video.duration) && Math.abs(video.duration - wanted) > 1.5 && video.currentTime < video.duration - 0.2) video.currentTime = video.duration;
    } catch (_) {}
  };
  const watched = new WeakSet();
  document.addEventListener("loadedmetadata", (e) => {
    const player = e.target.closest && e.target.closest(".html5-video-player");
    if (!player) return;
    skip(player);
    if (watched.has(player)) return;
    watched.add(player);
    new MutationObserver(() => skip(player)).observe(player, { attributes: true, attributeFilter: ["class"] });
  }, true);
})();
