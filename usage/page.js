// The owner's page: totals only, because totals are all there is.
const NAMES = { people: "Everyone", mac: "Mac", ios: "iPhone and iPad" };
const fmt = (n) => n.toLocaleString("en-US");
const label = (day) => new Date(day * 86400000).toLocaleDateString("en-US", { month: "short", day: "numeric", timeZone: "UTC" });

const STYLE = `
:root { color-scheme: light dark; --bg: #f6f6f5; --card: #fff; --ink: #191919; --dim: #666; --line: #e4e4e2; --series: #257de0; }
@media (prefers-color-scheme: dark) { :root { --bg: #111; --card: #191919; --ink: #efefef; --dim: #9c9c9c; --line: #2e2e2e; --series: #338ced; } }
* { box-sizing: border-box; }
body { margin: 0; background: var(--bg); color: var(--ink); font: 15px/1.5 -apple-system, system-ui, sans-serif; }
main { max-width: 960px; margin: 0 auto; padding: 36px 20px 60px; }
h1 { font-size: 24px; letter-spacing: -.3px; margin: 0 0 4px; } h2 { font-size: 15px; margin: 0 0 12px; }
p { color: var(--dim); margin: 0 0 20px; max-width: 68ch; }
.tiles { display: grid; grid-template-columns: repeat(auto-fit, minmax(150px, 1fr)); gap: 12px; margin-bottom: 12px; }
.card { background: var(--card); border: 1px solid var(--line); border-radius: 12px; padding: 16px; margin-bottom: 12px; min-width: 0; }
.tiles .card { margin: 0; } .card small { display: block; color: var(--dim); } .card b { font-size: 28px; line-height: 1.25; font-weight: 620; }
.plot { position: relative; } svg { display: block; width: 100%; height: 180px; overflow: visible; }
.axis { display: flex; justify-content: space-between; color: var(--dim); font-size: 12px; margin-top: 6px; } .top { position: absolute; top: -2px; left: 0; color: var(--dim); font-size: 12px; }
.hair, .dot { position: absolute; pointer-events: none; display: none; } .hair { top: 0; height: 180px; width: 1px; background: var(--dim); }
.dot { width: 10px; height: 10px; margin: -5px; border-radius: 50%; background: var(--series); box-shadow: 0 0 0 2px var(--card); }
.tip { position: absolute; top: 0; padding: 6px 10px; border-radius: 8px; background: var(--ink); color: var(--card); font-size: 13px; white-space: nowrap; pointer-events: none; display: none; }
table { width: 100%; border-collapse: collapse; font-variant-numeric: tabular-nums; } th, td { text-align: right; padding: 6px 8px; border-top: 1px solid var(--line); } th { color: var(--dim); font-weight: 500; }
th:first-child, td:first-child { text-align: left; } .scroll { overflow-x: auto; } summary { cursor: default; font-weight: 600; } details table { margin-top: 12px; }`;

const SCRIPT = `
for (const plot of document.querySelectorAll(".plot")) {
  const points = JSON.parse(plot.dataset.points), top = Number(plot.dataset.top), [hair, dot, tip] = [".hair", ".dot", ".tip"].map((s) => plot.querySelector(s));
  const at = (x) => {
    const w = plot.clientWidth, i = Math.max(0, Math.min(points.length - 1, Math.round(x / w * (points.length - 1)))), left = i / (points.length - 1) * w;
    hair.style.left = dot.style.left = left + "px"; dot.style.top = 180 - points[i][1] / top * 160 + "px";
    tip.textContent = points[i][1].toLocaleString("en-US") + "  ·  " + points[i][0];
    for (const e of [hair, dot, tip]) e.style.display = "block";
    tip.style.left = Math.max(0, Math.min(w - tip.offsetWidth, left + 12)) + "px";
    plot.dataset.at = i;
  };
  plot.onpointermove = (e) => at(e.clientX - plot.getBoundingClientRect().left);
  plot.onfocus = () => at(plot.clientWidth);
  plot.onkeydown = (e) => { const d = { ArrowLeft: -1, ArrowRight: 1 }[e.key]; if (d) at((Number(plot.dataset.at) + d) / (points.length - 1) * plot.clientWidth); };
  plot.onpointerleave = plot.onblur = () => { for (const e of [hair, dot, tip]) e.style.display = "none"; };
}`;

function chart(title, points) {
  const top = Math.max(4, ...points.map((p) => p[1]));
  const path = points.map(([, n], i) => `${i ? "L" : "M"}${((i / (points.length - 1)) * 1000).toFixed(1)} ${(180 - (n / top) * 160).toFixed(1)}`).join("");
  return `<section class="card"><h2>${title}</h2>
<div class="plot" tabindex="0" role="img" aria-label="${title}, the last ${points.length} days. The table below has the numbers." data-top="${top}" data-points='${JSON.stringify(points)}'>
<svg viewBox="0 0 1000 180" preserveAspectRatio="none" aria-hidden="true"><path d="M0 20H1000M0 180H1000" stroke="var(--line)" fill="none" vector-effect="non-scaling-stroke"/>
<path d="${path}" stroke="var(--series)" stroke-width="2" stroke-linejoin="round" fill="none" vector-effect="non-scaling-stroke"/></svg>
<span class="top">${fmt(top)}</span><i class="hair"></i><i class="dot"></i><span class="tip"></span></div>
<div class="axis"><span>${points[0][0]}</span><span>${points.at(-1)[0]}</span></div></section>`;
}

export function page(counts, downloads, day, active) {
  const fresh = (who, from) => counts.reduce((n, r) => n + (r.who === who && r.gap === 0 && r.day >= from ? r.n : 0), 0);
  const tile = (name, n) => `<div class="card"><small>${name}</small><b>${typeof n === "number" ? fmt(n) : n}</b></div>`;
  // Today isn't over, so the headline is yesterday.
  const last = day - 1, days = Array.from({ length: 90 }, (_, i) => last - 89 + i);
  const line = (window) => days.map((d) => [label(d), active(counts, "people", d, window)]);
  const file = (name) => downloads.filter((d) => d.file === name);
  const total = (name) => file(name).at(-1)?.n ?? "–";
  const row = (cells, tag = "td") => `<tr>${cells.map((c) => `<${tag}>${typeof c === "number" ? fmt(c) : c}</${tag}>`).join("")}</tr>`;
  const who = Object.keys(NAMES);
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Valerie usage numbers</title><style>${STYLE}</style></head><body><main>
<h1>Valerie usage numbers</h1><p>Only people who opted in are counted, so the real numbers are higher. Days are in UTC, and the big numbers are for yesterday, the last whole day.</p>
<div class="tiles">${tile("Daily users", active(counts, "people", last, 1))}${tile("Weekly users (7 days)", active(counts, "people", last, 7))}${tile("Monthly users (30 days)", active(counts, "people", last, 30))}${tile("Newly opted in (30 days)", fresh("people", last - 29))}</div>
${chart("Daily users", line(1))}${chart("Monthly users (the 30 days up to each day)", line(30))}
<section class="card"><h2>By device</h2><div class="scroll"><table>${row(["", "Daily", "Weekly", "Monthly", "Newly opted in"], "th")}
${who.map((w) => row([NAMES[w], active(counts, w, last, 1), active(counts, w, last, 7), active(counts, w, last, 30), fresh(w, last - 29)])).join("")}</table></div>
<small>Somebody with a Mac and an iPhone counts once in Everyone if they opted in to an ID and sync, and twice if not.</small></section>
<section class="card"><h2>Downloads so far</h2><div class="scroll"><table>${row(["Mac, from the website (Valerie.dmg)", total("dmg")])}${row(["Mac, updates and terminal installs (Valerie-macos.zip)", total("zip")])}</table></div>
<small>From GitHub, checked every six hours. iPhone downloads are in App Store Connect, which only you can open.</small></section>
<details class="card"><summary>Every day as a table</summary><div class="scroll"><table>${row(["Day", "Daily", "Weekly", "Monthly", "Mac", "iPhone and iPad"], "th")}
${[...days].reverse().map((d) => row([label(d), ...[1, 7, 30].map((w) => active(counts, "people", d, w)), active(counts, "mac", d, 1), active(counts, "ios", d, 1)])).join("")}</table></div></details>
</main><script>${SCRIPT}</script></body></html>`;
}
