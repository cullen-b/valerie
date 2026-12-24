// Streaming mode: covers email addresses, phone numbers, keys and your own words wherever they show, before they're painted.
// An expression: (hide, words) => stop. It runs in a world of its own (src/streaming.rs) in every frame and in Valerie's own
// pages. The page's text stays as it is, so sites, copying and agents work as before: only what's painted changes.
(hide, words) => {
  if (globalThis.valerieStreaming) globalThis.valerieStreaming();
  const has = (k) => hide.includes(k), KEYS = "sk-ant-|sk-proj-|sk_live_|sk_test_|rk_live_|pk_live_|github_pat_|gh[pousr]_|glpat-|xox[abps]-|xapp-|shpat_|AIza|ya29\\.|hf_|npm_|sk-";
  const file = /\.(png|jpe?g|gif|svg|webp|avif|ico|pdf|js|css|html|json|zip)$/i, digits = (s) => s.replace(/\D/g, "");
  const luhn = (d) => [...d].reverse().reduce((n, c, i) => n + (i % 2 ? (c * 2 > 9 ? c * 2 - 9 : c * 2) : +c), 0) % 10 === 0;
  const rules = [
    // While you're still typing one it has no ending yet, so "me@exa" counts too, but not "react@19" or "git@github.com:me".
    has("email") && [/[\p{L}\p{N}._%+-]+@[\p{L}\p{N}][\p{L}\p{N}.-]*(?!:)/gu, (m, editing) => !file.test(m) && (/@[^@]*[^.]\.\p{L}{2,}$/u.test(m) || (editing && /@\p{L}/u.test(m)))],
    has("key") && [new RegExp(`(?<![\\p{L}\\p{N}_])(?:(?:${KEYS})[\\w-]{16,}|A[KS]IA[A-Z0-9]{16}|eyJ[\\w-]{8,}\\.[\\w-]{8,}\\.[\\w-]{8,})`, "gu"), (m) => /\d/.test(m)],
    has("key") && [/-----BEGIN [A-Z ]*PRIVATE KEY[\s\S]*?(?:-----END [A-Z ]*-----|$)/g, () => true],
    (has("phone") || has("card")) && [/(?<![\p{L}\p{N}_.$€£#/-])[+(]?\d[\d ().+-]{6,24}\d(?![\p{L}\p{N}_])/gu, (m) => {
      const d = digits(m), groups = m.split(/\D+/).filter(Boolean);
      if (has("card") && (/^\d{3}-\d{2}-\d{4}$/.test(m) || (d.length >= 13 && d.length <= 19 && !/[.(+]/.test(m) && groups.every((g) => g.length >= 4) && /^(4|5[1-5]|2[2-7]|3[04-8]|6)/.test(d) && luhn(d)))) return true;
      if (!has("phone") || /^\d{4}-\d{2}-\d{2}/.test(m)) return false;
      if (m[0] === "+") return d.length >= 8 && d.length <= 15;
      if (d.length < 10 || d.length > 11 || !/[-.(]/.test(m)) return false;
      return m.includes(".") ? /^\d{3}\.\d{3}\.\d{4}$/.test(m) : groups.length >= 3;
    }],
    has("ip") && [/(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?![\d.])/g, (m) => !/^(0|10|127|192\.168|172\.(1[6-9]|2\d|3[01])|169\.254)\./.test(m) && m.split(".").every((n) => n < 256)],
    words.length && [new RegExp(words.map((w) => w.trim().replace(/[.*+?^${}()|[\]\\]/g, "\\$&").replace(/\s+/g, "\\s+")).filter(Boolean).join("|") || "(?!)", "giu"), () => true],
  ].filter(Boolean);
  const maybe = words.length ? /\S/ : /@|\d[\d ().-]{5}|[_-][A-Za-z0-9]|eyJ|AKIA|ASIA|AIza|PRIVATE KEY/;
  const found = (s, editing) => {
    const out = []; if (!maybe.test(s)) return out;
    for (const [re, ok] of rules) { re.lastIndex = 0; for (let m; (m = re.exec(s));) { if (!m[0]) { re.lastIndex++; continue; } if (ok(m[0], editing)) out.push([m.index, m.index + m[0].length]); } }
    return out;
  };

  // ---- text: painted over with a highlight where those are sure to show, else all of the element's own text is hidden
  const NAME = "valerie-streaming", can = globalThis.CSS && CSS.highlights && globalThis.Highlight, cover = can ? new Highlight() : null, at = new Map(), held = new Map();
  if (cover) { cover.priority = 1e6; CSS.highlights.set(NAME, cover); }
  const sheet = new CSSStyleSheet();
  sheet.replaceSync(`::highlight(${NAME}) { color: transparent !important; -webkit-text-fill-color: transparent !important; background-color: #8a8a94 !important; text-shadow: none !important; text-decoration: none !important; }
    input:is([type=email], [type=tel], [autocomplete~=email], [autocomplete~=username], [autocomplete~=tel], [autocomplete^=cc-]) { -webkit-text-security: disc !important; }`);
  // Elements that can get a shadow root: any that's new is looked at before each paint for a while, custom ones for good.
  const HOSTS = /^(article|aside|blockquote|body|div|footer|h[1-6]|header|main|nav|p|section|span)$/, roots = new Set(), hosts = new Set();
  let recent = [], watching = false;
  const watch = () => {
    const now = performance.now(); recent = recent.filter(([el, since]) => el.shadowRoot ? (enter(el.shadowRoot), false) : now - since < 3000);
    if (recent.length) requestAnimationFrame(watch); else watching = false;
  };
  const dress = (root) => { try { if (!root.adoptedStyleSheets.includes(sheet)) root.adoptedStyleSheets = [...root.adoptedStyleSheets, sheet]; } catch (_) {} };
  // Inline styles, with what was there before: put again when a site writes its own over them, taken away with the last text.
  const styled = new MutationObserver((all) => { for (const m of all) if (held.has(m.target)) hold(m.target); });
  const hold = (el, want) => {
    let h = held.get(el); if (!h) { held.set(el, (h = { n: 0, was: new Map(), want: {} })); styled.observe(el, { attributes: true, attributeFilter: ["style", "class"] }); }
    if (want) { for (const k in h.want) if (!(k in want)) back(el, h, k); h.want = want; }
    for (const [k, v] of Object.entries(h.want)) if (el.style.getPropertyPriority(k) !== "important" || h.now?.[k] !== el.style.getPropertyValue(k)) { h.was.set(k, [el.style.getPropertyValue(k), el.style.getPropertyPriority(k)]); el.style.setProperty(k, v, "important"); (h.now ||= {})[k] = el.style.getPropertyValue(k); }
    return h;
  };
  const back = (el, h, k) => { const [v, how] = h.was.get(k) || ["", ""]; if (v) el.style.setProperty(k, v, how); else el.style.removeProperty(k); h.was.delete(k); if (h.now) delete h.now[k]; };
  const free = (el) => { const h = held.get(el); if (!h) return; held.delete(el); for (const k of [...h.was.keys()]) back(el, h, k); if (!el.getAttribute("style")) el.removeAttribute("style"); };
  const SHOWN = { "-webkit-text-fill-color": "currentcolor", "-webkit-user-select": "text", "user-select": "text" }, HIDE = { "-webkit-text-fill-color": "transparent", "-webkit-text-stroke-width": "0", "text-shadow": "none" };
  const BAR = { ...HIDE, "text-decoration": "line-through #8a8a94 1.1em" }, DRAWN = { fill: "transparent", stroke: "none" };
  // WebKit paints no highlight in text that can't be selected, nor in text that it puts in a box of its own (in a flex box, a
  // button, beside a block …): those boxes belong to no element.
  const how = (el) => {
    if (el.namespaceURI === "http://www.w3.org/2000/svg") return DRAWN;
    const c = getComputedStyle(el), kids = el.children;
    const sure = cover && /^(inline|block|inline-block|table-cell|list-item|flow-root|contents)$/.test(c.display) && !/^(BUTTON|SELECT)$/.test(el.tagName) && c.columnCount === "auto" && c.columnWidth === "auto" && kids.length < 60 &&
      [...kids].every((k) => { const s = getComputedStyle(k); return /^(inline|ruby|none)/.test(s.display) || s.position === "absolute" || s.position === "fixed" || s.float !== "none"; });
    if (sure) return SHOWN;
    return kids.length && el.tagName !== "SELECT" ? HIDE : BAR;
  };
  const no = (c) => c.webkitUserSelect === "none" || c.userSelect === "none";
  const judge = (el) => {
    const own = !held.has(el) && no(getComputedStyle(el)), want = how(el), h = held.get(el); if (h && h.want === want) hold(el);
    else {
      hold(el, want).no ||= own;
      // A highlight looks at the style once, when it's added.
      getComputedStyle(el).getPropertyValue("-webkit-user-select"); if (cover) for (const m of at.values()) if (m.el === el) for (const r of m.spots) { cover.delete(r); cover.add(r); }
    }
    // What's hidden is this element's own text, not what the elements in it say.
    if (want === HIDE) for (const k of el.children) if (!held.has(k)) k.style.setProperty("-webkit-text-fill-color", "currentcolor");
  };
  const drop = (node) => {
    const old = at.get(node); if (!old) return; at.delete(node); for (const r of old.spots) cover.delete(r);
    const h = held.get(old.el); if (h && !--h.n) { if (h.want === HIDE) for (const k of old.el.children) if (!held.has(k)) k.style.removeProperty("-webkit-text-fill-color"); free(old.el); }
  };
  const mark = (node, spots) => {
    const el = node.parentElement.closest("select") || node.parentElement; judge(el); held.get(el).n++;
    at.set(node, { el, spots: cover ? spots.map(([a, b]) => { const r = document.createRange(); r.setStart(node, a); r.setEnd(node, b); cover.add(r); return r; }) : [] });
  };
  const text = (node) => {
    drop(node); const s = node.data, p = node.parentElement; if (s.length < 3 || !p || /^(SCRIPT|STYLE|NOSCRIPT|TITLE)$/.test(p.tagName)) return;
    let spots = found(s, p.isContentEditable);
    // One address in several pieces: <b>me</b>@example.com. All of it then.
    if (!spots.length && p.childNodes.length > 1 && s.includes("@") && p.textContent.length < 200 && found(p.textContent).length) {
      const t = document.createTreeWalker(p, NodeFilter.SHOW_TEXT); while (t.nextNode()) if (t.currentNode !== node && t.currentNode.length) { drop(t.currentNode); mark(t.currentNode, [[0, t.currentNode.length]]); }
      spots = [[0, s.length]];
    }
    if (spots.length) mark(node, spots);
  };

  // ---- a field's hint and a picture's description: taken off while it's on
  const hints = new Map();
  const unhint = (el, name) => { const v = el.getAttribute(name); if (v && found(v).length) { hints.set(el, [name, v]); el.setAttribute(name, ""); } };

  // ---- fields: dots instead of what's in them
  const dotted = new WeakSet();
  const field = (f) => {
    unhint(f, "placeholder");
    if (!/^(INPUT|TEXTAREA)$/.test(f.tagName) || /^(password|checkbox|radio|file|range|color|hidden)$/.test(f.type)) return;
    const hit = found(f.value || "", true).length > 0;
    if (hit !== dotted.has(f)) { if (hit) dotted.add(f); else dotted.delete(f); f.style.setProperty("-webkit-text-security", hit ? "disc" : "none", hit ? "important" : ""); if (!hit) f.style.removeProperty("-webkit-text-security"); }
  };

  const scan = (node) => {
    if (node.nodeType === 3) return text(node);
    if (node.nodeType !== 1 && node.nodeType !== 9 && node.nodeType !== 11) return;
    const w = document.createTreeWalker(node, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
    for (let n = node; n; n = w.nextNode()) {
      if (n.nodeType === 3) text(n);
      else if (n.nodeType === 1) { if (n.shadowRoot) enter(n.shadowRoot); else if (n.localName.includes("-")) hosts.add(n); else if (HOSTS.test(n.localName) && recent.length < 20000) recent.push([n, performance.now()]); if (n.localName === "input" || n.localName === "textarea") { fields.add(n); field(n); } else if (n.localName === "img") unhint(n, "alt"); }
    }
  };
  const fields = new Set();
  const seen = new MutationObserver((all) => {
    const again = new Set();
    for (const m of all) { if (m.type === "characterData") again.add(m.target); else for (const n of m.addedNodes) if (n.isConnected) again.add(n); }
    for (const n of again) scan(n);
    if (hosts.size) late(); if (recent.length && !watching) { watching = true; requestAnimationFrame(watch); }
  });
  const enter = (root) => { if (roots.has(root)) return; roots.add(root); dress(root); seen.observe(root, { childList: true, subtree: true, characterData: true }); scan(root); };
  const late = () => { for (const h of hosts) if (h.shadowRoot) { hosts.delete(h); enter(h.shadowRoot); } else if (!h.isConnected) hosts.delete(h); };
  // What no mutation tells: a value set by a script, a shadow root made later, a site that put its own styles in place of ours.
  const sweep = () => {
    late(); if (roots.size < 200) for (const r of [...roots]) for (const el of r.querySelectorAll("article,aside,blockquote,body,div,footer,h1,h2,h3,h4,h5,h6,header,main,nav,p,section,span")) if (el.shadowRoot) enter(el.shadowRoot);
    for (const r of roots) if (r !== document && !r.host.isConnected) roots.delete(r); else dress(r);
    for (const f of fields) if (f.isConnected) field(f); else fields.delete(f);
    for (const n of at.keys()) if (!n.isConnected) drop(n);
    for (const el of [...held.keys()]) judge(el);
  };
  const typed = (e) => { const f = e.composedPath()[0]; if (f && f.tagName) field(f); };
  // The small yellow label that a title makes, while the mouse is on it.
  let bare = null;
  const over = (e) => {
    if (bare) { if (!bare[0].title) bare[0].title = bare[1]; bare = null; }
    const el = e.composedPath().find((n) => n.title); if (el && typeof el.title === "string" && found(el.title).length) { bare = [el, el.title]; el.title = ""; }
  };
  // Text that can't be selected had to become selectable for its cover to show, but it still isn't yours to select.
  const picking = (e) => {
    let p = e.composedPath().find((n) => n.nodeType === 1); if (held.get(p)?.want !== SHOWN) return;
    if (held.get(p).no) return e.preventDefault();
    while ((p = p.parentElement || p.getRootNode().host)) { const c = getComputedStyle(p); if (no(c)) return e.preventDefault(); if (/^(text|all|contain)$/.test(c.userSelect)) return; }
  };
  enter(document); addEventListener("selectstart", picking, true);
  addEventListener("input", typed, true); addEventListener("change", typed, true); addEventListener("focus", typed, true); addEventListener("mouseover", over, true);
  const timer = setInterval(sweep, 700);
  return (globalThis.valerieStreaming = () => {
    globalThis.valerieStreaming = null; clearInterval(timer); seen.disconnect(); styled.disconnect(); removeEventListener("selectstart", picking, true); if (can) CSS.highlights.delete(NAME);
    removeEventListener("input", typed, true); removeEventListener("change", typed, true); removeEventListener("focus", typed, true); removeEventListener("mouseover", over, true);
    if (bare && !bare[0].title) bare[0].title = bare[1];
    for (const r of roots) try { r.adoptedStyleSheets = [...r.adoptedStyleSheets].filter((s) => s !== sheet); } catch (_) {}
    for (const f of fields) if (dotted.has(f)) f.style.removeProperty("-webkit-text-security");
    for (const n of [...at.keys()]) drop(n);
    for (const [el, [name, v]] of hints) if (!el.getAttribute(name)) el.setAttribute(name, v);
  });
}
