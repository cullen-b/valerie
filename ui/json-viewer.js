// ---------- JSON pages: a tree you can fold, search and copy from (pages.json_viewer) ----------
// Loaded on demand by Valerie, only when a page is JSON. Receives (getCfg, post, tr, darkWanted, toast) from content.js.
const LIMIT = 40e6, PIECE = 400, OPEN = 2500;
const pre = document.querySelector("pre"), text = (pre ? pre.textContent : document.body ? document.body.textContent : "") || "";

// A tree over the text itself: [type, start, end, children, key]. JSON.parse would round long numbers and drop repeated keys.
function parse(s) {
  let i = 0;
  const ws = () => { for (let c; (c = s.charCodeAt(i)) === 32 || c === 10 || c === 13 || c === 9;) i++; };
  const bad = () => { throw new SyntaxError("at " + i); };
  const str = () => { const a = i++; for (;;) { const q = s.indexOf('"', i); if (q < 0) bad(); let b = q; while (s[b - 1] === "\\") b--; i = q + 1; if (!((q - b) & 1)) return [a, i]; } };
  const num = /-?\d+(\.\d+)?([eE][+-]?\d+)?/y, word = /true|false|null/y;
  const value = (key) => {
    ws(); const c = s[i], a = i;
    if (c === "{" || c === "[") {
      const kids = [], end = c === "{" ? "}" : "]"; i++; ws();
      if (s[i] === end) { i++; return [c, a, i, kids, key]; }
      for (;;) {
        ws(); let k = kids.length;
        if (c === "{") { if (s[i] !== '"') bad(); const [x, y] = str(); k = JSON.parse(s.slice(x, y)); ws(); if (s[i++] !== ":") bad(); }
        kids.push(value(k)); ws();
        if (s[i] === ",") { i++; continue; } if (s[i] === end) { i++; return [c, a, i, kids, key]; } bad();
      }
    }
    if (c === '"') { str(); return ["s", a, i, null, key]; }
    for (const [re, t] of [[num, "n"], [word, "w"]]) { re.lastIndex = i; const m = re.exec(s); if (m) { i = re.lastIndex; return [t, a, i, null, key]; } }
    bad();
  };
  if (s.charCodeAt(0) === 0xfeff) i = 1; if (s.startsWith(")]}'", i)) i += 4;
  const all = []; for (ws(); i < s.length; ws()) all.push(value(all.length));
  if (!all.length) bad();
  // One value a line (JSON Lines) reads as a list.
  return all.length === 1 ? ((all[0][4] = null), all[0]) : ["[", 0, s.length, all, null];
}

let root = null; try { if (text.length < LIMIT) root = parse(text); } catch (_) {}
// A lone word or number isn't worth a viewer, and what isn't JSON stays as it came.
if (root && root[3]) {
  const el = (tag, cls, t) => { const e = document.createElement(tag); if (cls) e.className = cls; if (t != null) e.textContent = t; return e; };
  const cfg = getCfg(), accent = cfg.accent || "#9d8cff", raw = (n) => text.slice(n[1], n[2]), str = (n) => { try { return JSON.parse(raw(n)); } catch (_) { return raw(n); } };
  const step = (k) => typeof k === "number" ? `[${k}]` : /^[A-Za-z_$][\w$]*$/.test(k) ? "." + k : `[${JSON.stringify(k)}]`;
  const nice = (path) => path.replace(/^\./, "") || "$";
  const sheet = new CSSStyleSheet();
  sheet.replaceSync(`
    :root { color-scheme: light dark; --paper: #fff; --ink: #23242b; --soft: #8b8d99; --line: #e6e6ec; --key: #5a3fc0; --s: #17714a; --n: #a8480f; --w: #1c63b7; --over: #f4f3fa; }
    :root.dark { --paper: #17181d; --ink: #dfe0e6; --soft: #7f8290; --line: #2b2d36; --key: #b7a5ff; --s: #86d3a6; --n: #efb07c; --w: #86bbfb; --over: #20222a; }
    body { margin: 0; background: var(--paper); color: var(--ink); }
    #tree, #plain { font: 13px/1.65 ui-monospace, "SF Mono", Menlo, Consolas, monospace; padding: 14px 20px 40vh 14px; tab-size: 2; }
    #plain { margin: 0; white-space: pre-wrap; overflow-wrap: anywhere; }
    .row { position: relative; padding-left: 18px; white-space: pre-wrap; overflow-wrap: anywhere; }
    .row:hover { background: var(--over); }
    .kids { margin-left: 8px; padding-left: 12px; border-left: 1px solid var(--line); }
    .kids:has(> .row:hover) { border-left-color: ${accent}; }
    .fold { all: unset; position: absolute; left: 0; top: 0; width: 18px; height: 1.65em; cursor: default; }
    .fold::before { content: ""; position: absolute; left: 5px; top: calc(.825em - 4px); border: 4px solid transparent; border-left: 6px solid var(--soft); border-right: 0; transition: transform .12s; }
    .open > .fold::before { transform: rotate(90deg); }
    .fold:hover::before { border-left-color: var(--ink); } .fold:focus-visible, .key:focus-visible { outline: 2px solid ${accent}; outline-offset: 1px; border-radius: 3px; }
    .key { all: unset; color: var(--key); cursor: copy; } .key:hover { text-decoration: underline; text-underline-offset: 3px; }
    .i .key { color: var(--soft); } .p, .many { color: var(--soft); } .s { color: var(--s); } .n { color: var(--n); } .w { color: var(--w); }
    .s a { color: inherit; text-underline-offset: 3px; text-decoration-color: color-mix(in srgb, currentColor 40%, transparent); }
    .more { all: unset; margin-left: 18px; color: ${accent}; cursor: default; } .more:hover { text-decoration: underline; }
    #find { position: fixed; top: 10px; right: 14px; display: flex; gap: 2px; align-items: center; padding: 3px; border-radius: 9px; background: color-mix(in srgb, var(--paper) 86%, transparent);
            -webkit-backdrop-filter: blur(14px); box-shadow: 0 0 0 1px var(--line), 0 4px 14px rgb(0 0 0 / .07); font: 12.5px/1 -apple-system, system-ui, sans-serif; }
    #find input { all: unset; width: 210px; padding: 6px 8px; font: 12.5px/1.2 ui-monospace, "SF Mono", Menlo, Consolas, monospace; } #find input::placeholder { color: var(--soft); }
    #find button { all: unset; padding: 6px 9px; border-radius: 6px; color: var(--soft); } #find button:hover { color: var(--ink); background: var(--over); } #find button[aria-pressed=true] { color: var(--ink); background: var(--over); }
    #find :focus-visible { outline: 2px solid ${accent}; border-radius: 6px; } #none { font: 13px/1.5 -apple-system, system-ui, sans-serif; color: var(--soft); padding: 4px 18px; }
    @media (prefers-reduced-motion: reduce) { .fold::before { transition: none; } } @media (max-width: 560px) { #find input { width: 130px; } } @media print { #find { display: none; } }`);
  document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
  const look = () => document.documentElement.classList.toggle("dark", matchMedia("(prefers-color-scheme: dark)").matches || !!darkWanted()); look();
  matchMedia("(prefers-color-scheme: dark)").addEventListener("change", look);

  const count = (n) => n[0] === "{" ? (n[3].length === 1 ? tr("1 key") : `${n[3].length.toLocaleString()} ${tr("keys")}`) : n[3].length === 1 ? tr("1 item") : `${n[3].length.toLocaleString()} ${tr("items")}`;
  let room = OPEN;
  const leaf = (n) => {
    if (n[0] !== "s") return el("span", n[0], raw(n));
    const s = str(n), e = el("span", "s"), long = raw(n).length > 4000;
    if (/^https?:\/\/[^\s"<>]+$/.test(s)) { const a = el("a", "", s); a.href = s; a.rel = "noopener"; e.append('"', a, '"'); }
    else { e.textContent = long ? raw(n).slice(0, 4000) : raw(n); if (long) { const b = el("button", "more", tr("Show the rest")); b.onclick = () => { e.textContent = raw(n); }; e.append("… ", b); } }
    return e;
  };
  // `name`: what to call it in a list of results, instead of its key.
  const row = (n, path, last, name) => {
    const box = document.createDocumentFragment(), r = el("div", "row" + (typeof n[4] === "number" && !name ? " i" : "")), key = name ?? n[4];
    r.dataset.path = nice(path);
    if (key != null) { const k = el("button", "key", name ?? (typeof key === "number" ? String(key) : JSON.stringify(key))); k.title = tr("Copy path") + ": " + nice(path); k.onclick = () => copy(nice(path)); r.append(k, el("span", "p", ": ")); }
    const comma = last ? "" : ",";
    if (!n[3]) { r.append(leaf(n), el("span", "p", comma)); box.append(r); return box; }
    const [a, b] = n[0] === "{" ? "{}" : "[]";
    if (!n[3].length) { r.append(el("span", "p", a + b + comma)); box.append(r); return box; }
    const f = el("button", "fold"), head = el("span", "p", a), tail = el("span"), kids = el("div", "kids"), end = el("div", "row"); end.append(el("span", "p", b + comma));
    tail.append(el("span", "many", " " + count(n) + " "), el("span", "p", b + comma)); r.append(f, head, tail); box.append(r, kids, end);
    let filled = 0;
    const fill = () => {
      const upto = Math.min(n[3].length, filled + PIECE), more = kids.querySelector(":scope > .more"); if (more) more.remove();
      for (; filled < upto; filled++) { const c = n[3][filled]; kids.append(row(c, path + step(c[4]), filled === n[3].length - 1)); }
      if (filled < n[3].length) { const m = el("button", "more", `${tr("Show more")} (${(n[3].length - filled).toLocaleString()})`); m.onclick = fill; kids.append(m); }
    };
    const set = (on) => { r.classList.toggle("open", on); f.setAttribute("aria-expanded", on); kids.hidden = end.hidden = !on; tail.hidden = on; if (on && !filled) fill(); };
    f.setAttribute("aria-label", tr("Fold") + " " + (path ? nice(path) : tr("everything"))); f.onclick = (e) => { const on = !r.classList.contains("open"); set(on); if (e.altKey) for (const x of kids.querySelectorAll(":scope > .row > .fold")) if ((x.getAttribute("aria-expanded") === "true") !== on) x.click(); };
    r.ondblclick = (e) => { if (e.target === r || e.target.classList.contains("p") || e.target.classList.contains("many")) f.click(); };
    const fits = room > 0 && n[3].length <= room; if (fits) room -= n[3].length; set(fits || (n === root)); return box;
  };
  const copy = (s) => { const done = () => toast(tr("Copied") + " " + s); navigator.clipboard && navigator.clipboard.writeText ? navigator.clipboard.writeText(s).then(done, () => old(s, done)) : old(s, done); };
  const old = (s, done) => { const t = el("textarea"); t.value = s; t.style.cssText = "position:fixed;opacity:0"; document.body.append(t); t.select(); document.execCommand("copy"); t.remove(); done(); };

  // items[].name, users[2]["first name"]: every value there. Anything else is looked for in the keys and values.
  const at = (q) => {
    const steps = []; let rest = q.trim().replace(/^\$/, ""); if (rest && !/^[.[]/.test(rest)) rest = "." + rest;
    while (rest) { const m = rest.match(/^\.([^.[\]\s]+)|^\[(\d*)\]|^\[("(?:[^"\\]|\\.)*")\]/); if (!m) return []; steps.push(m[1] ?? (m[3] ? JSON.parse(m[3]) : m[2] === "" ? null : +m[2])); rest = rest.slice(m[0].length); }
    let here = [[root, ""]];
    for (const s of steps) { const next = []; for (const [n, p] of here) for (const c of n[3] || []) if (s === null ? n[0] === "[" : c[4] === s) next.push([c, p + step(c[4])]); here = next; }
    return here;
  };
  const having = (q) => {
    const want = q.trim().toLowerCase(), hits = [], left = [[root, ""]];
    while (left.length && hits.length < 1000) { const [n, p] = left.pop(); if ((typeof n[4] === "string" && n[4].toLowerCase().includes(want)) || (!n[3] && raw(n).toLowerCase().includes(want))) hits.push([n, p]); if (n[3]) for (let i = n[3].length - 1; i >= 0; i--) left.push([n[3][i], p + step(n[3][i][4])]); }
    return hits;
  };
  const tree = el("div"); tree.id = "tree"; const plain = el("pre"); plain.id = "plain"; plain.hidden = true;
  const show = (q) => {
    const all = document.createDocumentFragment(); room = OPEN;
    if (!q.trim()) all.append(row(root, "", true));
    else { let hits = []; try { hits = at(q); } catch (_) {} if (!hits.length) hits = having(q); room = 600; for (const [n, p] of hits.slice(0, 1000)) all.append(row(n, p, true, nice(p))); if (!hits.length) { const none = el("p", "", tr("Nothing here has that path, key or value.")); none.id = "none"; all.append(none); } }
    tree.replaceChildren(all);
  };
  const find = el("div"), box = el("input"), rawButton = el("button", "", tr("Raw")); find.id = "find"; box.type = "search"; box.placeholder = tr("Path, key or value"); box.setAttribute("aria-label", box.placeholder); box.spellcheck = false; box.autocomplete = "off";
  let wait = 0; box.oninput = () => { clearTimeout(wait); wait = setTimeout(() => { if (rawButton.getAttribute("aria-pressed") === "true") rawButton.click(); show(box.value); scrollTo(0, 0); }, text.length > 1e6 ? 250 : 60); };
  box.onkeydown = (e) => { if (e.key === "Escape") { e.stopPropagation(); if (box.value) { box.value = ""; show(""); } else box.blur(); } };
  rawButton.setAttribute("aria-pressed", "false"); rawButton.onclick = () => { const on = plain.hidden; if (on && !plain.textContent) plain.textContent = text; plain.hidden = !on; tree.hidden = on; rawButton.setAttribute("aria-pressed", String(on)); };
  // The path under the mouse, where you'd type one.
  tree.addEventListener("mouseover", (e) => { const r = e.target.closest(".row"); box.placeholder = (r && r.dataset.path) || tr("Path, key or value"); }); tree.addEventListener("mouseleave", () => { box.placeholder = tr("Path, key or value"); });
  find.append(box, rawButton);
  for (const e of [...document.body.childNodes]) if (e.localName !== "valerie-ui") e.remove();
  document.body.append(tree, plain, find); show("");
  window.__valerieJson = text; // for agents that read this tab
  // `json` in the console, as in other browsers' viewers.
  if (!("json" in window)) Object.defineProperty(window, "json", { configurable: true, get() { const v = JSON.parse(text); Object.defineProperty(window, "json", { value: v, writable: true, configurable: true }); return v; } });
}
