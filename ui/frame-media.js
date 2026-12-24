// Runs in every frame inside a page, before the frame's own scripts, called with (CFG). content.js does this for the page
// itself: a player in a tab you haven't looked at yet waits, and one that plays when you leave the tab pops out.
if (window.top === window) return;
const origins = location.ancestorOrigins, top = origins && origins.length ? origins[origins.length - 1] : "";
const host = top.replace(/^[a-z]+:\/\//, "").replace(/:\d+$/, "").toLowerCase();
// `sites:` settings are about the site in the address bar; the longest pattern wins.
const matches = (p) => {
  const re = (g) => new RegExp("^" + g.split("*").map((x) => x.replace(/[.+?^${}()|[\]\\]/g, "\\$&")).join(".*") + "$", "i");
  return p.includes("://") ? re(p).test(top + "/") : re(p).test(host) || re("*." + p).test(host);
};
const own = CFG.sites.filter(([p]) => matches(p)).sort((a, b) => b[0].length - a[0].length)[0];
const play = HTMLMediaElement.prototype.play, hidden = () => document.visibilityState !== "visible";
// WebKit doesn't start a video with sound in a hidden page, and doesn't try again once the page shows.
const unstarted = () => [...document.querySelectorAll("video[autoplay], audio[autoplay]")].filter((m) => m.paused && !m.ended && !m.played.length);
if (hidden() && (own ? own[1] : CFG.autoplay_in_background)) {
  document.addEventListener("visibilitychange", () => { for (const m of unstarted()) play.call(m).catch(() => {}); }, { once: true });
} else if (hidden()) {
  const waiting = new Map(); // player -> the [resolve, reject] of each promise that play() returned while it waited
  const held = function () {
    if (!hidden()) return play.call(this);
    return new Promise((yes, no) => waiting.set(this, [...(waiting.get(this) || []), [yes, no]]));
  };
  // The autoplay attribute doesn't go through play().
  const onPlay = (e) => {
    const m = e.target;
    if (hidden() && m instanceof HTMLMediaElement && !waiting.has(m)) { m.pause(); waiting.set(m, []); }
  };
  HTMLMediaElement.prototype.play = held;
  document.addEventListener("play", onPlay, true);
  const shown = () => {
    if (hidden()) return;
    document.removeEventListener("visibilitychange", shown);
    document.removeEventListener("play", onPlay, true);
    if (HTMLMediaElement.prototype.play === held) HTMLMediaElement.prototype.play = play;
    for (const m of unstarted()) if (!waiting.has(m)) waiting.set(m, []);
    for (const [m, asked] of waiting) play.call(m).then(() => asked.forEach((p) => p[0]()), (e) => asked.forEach((p) => p[1](e)));
    waiting.clear();
  };
  document.addEventListener("visibilitychange", shown);
}
if (CFG.picture_in_picture_on_leave) {
  let out = null;
  document.addEventListener("visibilitychange", () => {
    try {
      if (hidden()) {
        out = [...document.querySelectorAll("video")].find((v) => !v.paused && !v.muted && v.readyState > 2 && v.webkitPresentationMode === "inline" &&
          v.webkitSupportsPresentationMode && v.webkitSupportsPresentationMode("picture-in-picture")) || null;
        if (out) out.webkitSetPresentationMode("picture-in-picture");
      } else if (out) {
        if (out.webkitPresentationMode === "picture-in-picture") out.webkitSetPresentationMode("inline");
        out = null;
      }
    } catch (_) {}
  });
}
