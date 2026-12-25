// Runs in the page and every frame in it, before their own scripts, called with (CFG): pages.self_playing_videos.
// A video or sound that the page starts by itself stays paused until the first click or key press in the page.
const origins = location.ancestorOrigins, framed = window.top !== window;
const top = framed ? (origins && origins.length ? origins[origins.length - 1] : "") : location.origin;
const host = top.replace(/^[a-z]+:\/\//, "").replace(/:\d+$/, "").toLowerCase();
// `sites:` settings are about the site in the address bar; the longest pattern wins.
const matches = (p) => {
  const re = (g) => new RegExp("^" + g.split("*").map((x) => x.replace(/[.+?^${}()|[\]\\]/g, "\\$&")).join(".*") + "$", "i");
  return p.includes("://") ? re(p).test(top + "/") : re(p).test(host) || re("*." + p).test(host);
};
const own = CFG.sites.filter(([p]) => matches(p)).sort((a, b) => b[0].length - a[0].length)[0];
const how = own ? own[1] : CFG.all;
if (how !== "muted" && how !== "block" || !navigator.userActivation) return;
const play = HTMLMediaElement.prototype.play;
// Not userActivation.hasBeenActive: Valerie's own scripts set that too. An agent's click isn't trusted, but the page is active then.
let touched = false;
for (const kind of ["pointerdown", "keydown", "click"]) addEventListener(kind, (e) => { touched = touched || e.isTrusted || navigator.userActivation.isActive; }, true);
const may = (m) => touched || (how === "muted" && (m.muted || m.volume === 0));
HTMLMediaElement.prototype.play = function () {
  if (may(this)) return play.call(this);
  return Promise.reject(new DOMException("Videos don't start by themselves here: play() needs a click or a key press first.", "NotAllowedError"));
};
// The autoplay attribute doesn't go through play(), and a muted video may turn its sound on once it plays.
for (const kind of ["play", "volumechange"]) document.addEventListener(kind, (e) => {
  const m = e.target;
  if (m instanceof HTMLMediaElement && !m.paused && !may(m)) m.pause();
}, true);
