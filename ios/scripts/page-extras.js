// Hiding things on a page: what you hid on this site, and the thing under your finger while you pick. Everything you pick is
// answered with its place on the screen, for the frame that Valerie draws around it.
function hide(list) { setPageStyle("hidden", list.map((s) => s + " { display: none !important; }").join("\n")); }
hide(forSite(SETTINGS.hidden) || []);
let picked = null;
const pickable = (el) => el && el !== document.body && el !== document.documentElement;
function placeOf(el) { const r = el.getBoundingClientRect(); return [r.left, r.top, r.width, r.height].map(String).concat(pickable(el.parentElement) ? "more" : ""); }
function pick(x, y) { const el = document.elementFromPoint(x, y); picked = pickable(el) ? el : null; return picked ? placeOf(picked) : []; }
function bigger() {
  if (!picked) return [];
  const was = picked.getBoundingClientRect();
  // A box of the same size around it would look as if nothing happened.
  for (let el = picked.parentElement; pickable(el); el = el.parentElement) {
    picked = el;
    const r = el.getBoundingClientRect();
    if (r.width > was.width + 2 || r.height > was.height + 2) break;
  }
  return placeOf(picked);
}
function take() { const s = picked && picked.isConnected ? selectorFor(picked) : ""; picked = null; return s ? [s] : []; }

// What you typed into the page and haven't sent, so that it isn't put away behind your back.
const written = new Set();
addEventListener("input", (e) => { const el = e.composedPath()[0]; if (e.isTrusted && el.nodeType === 1 && el.type !== "search") written.add(el); }, { capture: true, passive: true });
addEventListener("submit", () => written.clear(), { capture: true, passive: true });
function halfFilled() {
  const holds = (el) => el.isConnected && (el.isContentEditable ? el.textContent.trim() !== "" : el.type === "checkbox" || el.type === "radio" ? el.checked !== el.defaultChecked : !!el.value && el.value !== el.defaultValue);
  return [...written].some(holds) ? ["yes"] : [];
}

// The biggest video that plays, or else the biggest one, floats over everything. ["none"] without one.
async function mini() {
  const size = (v) => { const r = v.getBoundingClientRect(); return r.width * r.height; };
  const v = [...document.querySelectorAll("video")].filter((v) => v.readyState > 0 && size(v) > 0).sort((a, b) => a.paused - b.paused || size(b) - size(a))[0];
  if (!v) return ["none"];
  if (v.webkitPresentationMode === "picture-in-picture") { v.webkitSetPresentationMode("inline"); return ["back"]; }
  v.disablePictureInPicture = false;
  if (!v.webkitSupportsPresentationMode || !v.webkitSupportsPresentationMode("picture-in-picture")) return ["no"];
  if (v.paused) { try { await v.play(); } catch (_) { /* It floats without playing then. */ } }
  v.webkitSetPresentationMode("picture-in-picture");
  return ["ok"];
}

// The article as Markdown, with its links, lists, tables and code; a page without one gives its title and address.
function markdown() {
  const SKIP = "nav, aside, footer, form, button, script, style, noscript, iframe, svg, [aria-hidden=true], [role=navigation], [role=complementary]";
  const BLOCK = /^(P|DIV|SECTION|ARTICLE|MAIN|HEADER|FIGURE|FIGCAPTION|UL|OL|LI|DL|DT|DD|PRE|BLOCKQUOTE|TABLE|HR|H[1-6]|DETAILS|SUMMARY)$/;
  const seen = (el) => !el.matches(SKIP) && (el.tagName === "IMG" || el.tagName === "BR" || el.getClientRects().length > 0);
  const web = (u) => /^https?:/.test(u || "") ? u.replace(/\(/g, "%28").replace(/\)/g, "%29") : "";
  const words = (s) => s.replace(/\s+/g, " ").replace(/([\\`*_\[\]])/g, "\\$1");
  const around = (mark, s) => s.trim() ? s.replace(/^(\s*)([\s\S]*?)(\s*)$/, (_, a, b, c) => a + mark + b + mark + c) : s;
  const inline = (node) => {
    let out = "";
    for (const c of node.childNodes) {
      if (c.nodeType === 3) { out += words(c.data); continue; }
      if (c.nodeType !== 1 || !seen(c)) continue;
      const tag = c.tagName;
      if (tag === "BR") out += "  \n";
      else if (tag === "IMG") { const src = web(c.currentSrc || c.src); if (src) out += `![${words(c.alt || "")}](${src})`; }
      else if (tag === "CODE" || tag === "KBD") { const t = c.textContent, f = t.includes("`") ? ["`` ", " ``"] : ["`", "`"]; out += f[0] + t + f[1]; }
      else {
        const inner = inline(c);
        if (tag === "A" && web(c.href) && inner.trim()) out += `[${inner.trim()}](${web(c.href)})`;
        else if (tag === "STRONG" || tag === "B") out += around("**", inner);
        else if (tag === "EM" || tag === "I") out += around("*", inner);
        else out += inner;
      }
    }
    return out;
  };
  const list = (el, deep) => {
    let n = el.tagName === "OL" ? el.start || 1 : 0;
    const out = [];
    for (const li of el.children) {
      if (li.tagName !== "LI" || !seen(li)) continue;
      const mark = n ? `${n++}. ` : "- ", lists = [];
      let text = "";
      for (const c of li.childNodes) {
        if (c.nodeType === 1 && /^[UO]L$/.test(c.tagName)) lists.push(c);
        else if (c.nodeType === 3) text += words(c.data);
        else if (c.nodeType === 1 && seen(c)) text += (text.trim() && BLOCK.test(c.tagName) ? " " : "") + inline({ childNodes: [c] });
      }
      out.push("  ".repeat(deep) + mark + text.trim().replace(/\n/g, "\n" + "  ".repeat(deep + 1)));
      for (const l of lists) { const inner = list(l, deep + 1); if (inner) out.push(inner); }
    }
    return out.join("\n");
  };
  const table = (el) => {
    const rows = [...el.rows].map((r) => [...r.cells].map((c) => inline(c).trim().replace(/\s*\n\s*/g, " ").replace(/\|/g, "\\|")));
    if (!rows.length) return "";
    const wide = Math.max(...rows.map((r) => r.length)), line = (r) => "| " + Array.from({ length: wide }, (_, i) => r[i] || "").join(" | ") + " |";
    return [line(rows[0]), "|" + " --- |".repeat(wide), ...rows.slice(1).map(line)].join("\n");
  };
  const blocks = (el) => {
    const out = [];
    let text = "";
    const flush = () => { if (text.trim()) out.push(text.trim()); text = ""; };
    for (const c of el.childNodes) {
      if (c.nodeType === 3) { text += words(c.data); continue; }
      if (c.nodeType !== 1 || c === head || !seen(c)) continue;
      const tag = c.tagName;
      if (!BLOCK.test(tag) && !c.querySelector("p, ul, ol, table, pre, h1, h2, h3, h4, blockquote")) { text += inline({ childNodes: [c] }); continue; }
      flush();
      if (/^H[1-6]$/.test(tag)) { const t = inline(c).trim().replace(/\s*\n\s*/g, " "); if (t) out.push("#".repeat(+tag[1]) + " " + t); }
      else if (tag === "UL" || tag === "OL") out.push(list(c, 0));
      else if (tag === "PRE") { const t = c.textContent.replace(/\n$/, ""), f = t.includes("```") ? "````" : "```"; out.push(f + "\n" + t + "\n" + f); }
      else if (tag === "BLOCKQUOTE") out.push(blocks(c).join("\n\n").replace(/^/gm, "> "));
      else if (tag === "TABLE") out.push(table(c));
      else if (tag === "HR") out.push("---");
      else out.push(...blocks(c));
    }
    flush();
    return out.filter(Boolean);
  };
  const root = articleRoot(), at = `<${location.href}>`, head = root && (root.querySelector("h1") || document.querySelector("h1"));
  if (!root) return [`[${words(document.title.trim() || location.hostname)}](${web(location.href)})`, "link"];
  const title = "# " + words((head && head.textContent.trim() || document.title).trim());
  return [[title, at, ...blocks(root)].join("\n\n") + "\n", "page"];
}
