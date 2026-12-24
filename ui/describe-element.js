// What a coding agent needs to know about an element that you pointed at (copy_element, ask_user). An expression: a function of
// the element. Sent to the page only when you point at something.
(el) => {
  const cut = (s, n) => { s = String(s || ""); return s.length > n ? s.slice(0, n) + "…" : s; };
  const r = el.getBoundingClientRect();
  const where = (file, line) => file ? cut(String(file).replace(/^https?:\/\/[^/]+/, "").replace(/^\/@fs/, "").replace(/\?.*$/, ""), 300) + (line ? ":" + line : "") : "";

  // ---- which component made it, and where that is written (development builds only)
  const names = []; let framework = "", source = "", built = false;
  const add = (n) => { if (n && /^[\w$.()]{3,80}$/.test(n) && names[names.length - 1] !== n && names.length < 6) names.push(n); };
  try {
    const key = (start) => { for (let e = el, i = 0; e && i < 30; e = e.parentElement, i++) { const k = Object.keys(e).find((k) => k.startsWith(start)); if (k) return e[k]; } return null; };
    const fiber = key("__reactFiber$") || key("__reactInternalInstance$");
    if (fiber) {
      framework = "React";
      for (let f = fiber, i = 0; f && i < 200; f = f.return, i++) {
        const t = f.type; if (t && typeof t !== "string") add(t.displayName || t.name || (t.render && (t.render.displayName || t.render.name)) || (t.type && (t.type.displayName || t.type.name)));
        if (source) continue;
        if (f._debugSource) source = where(f._debugSource.fileName, f._debugSource.lineNumber);
        else if (f._debugStack && f._debugStack.stack) {
          // React 19 keeps the stack of the JSX: its first line outside of libraries is the file.
          for (const l of String(f._debugStack.stack).split("\n").slice(0, 12)) {
            const m = l.match(/((?:https?|file|webpack-internal|rsc|about):\/\/[^\s)]+|\/[^\s)]+?):(\d+):\d+\)?$/);
            if (m && !/node_modules|\/\.vite\/deps|react-(dom|server|stack)|jsx-(dev-)?runtime|react_|_next\/static\/chunks\/(webpack|main)/.test(m[1])) { source = where(m[1].replace(/^webpack-internal:\/{3}(\([^)]*\)\/)?(\.\/)?/, ""), m[2]); built = true; break; }
          }
        }
      }
    }
    if (!framework) {
      let c = null; for (let e = el, i = 0; e && !c && i < 30; e = e.parentElement, i++) c = e.__vueParentComponent || (e.__vue__ && { type: e.__vue__.$options, parent: null });
      if (c) { framework = "Vue"; for (let i = 0; c && i < 60; c = c.parent, i++) { const t = c.type || {}; if (!source) source = where(t.__file); add(t.name || t.__name || (t.__file || "").split("/").pop().replace(/\.vue$/, "")); } }
    }
    for (let e = el, i = 0; e && !source && i < 30; e = e.parentElement, i++) {
      const s = e.__svelte_meta && e.__svelte_meta.loc; if (s) { framework = framework || "Svelte"; source = where(s.file, s.line); break; }
      const a = e.getAttribute && e.getAttribute("data-astro-source-file"); if (a) { framework = framework || "Astro"; source = where(a, (e.getAttribute("data-astro-source-loc") || "").split(":")[0]); break; }
    }
  } catch (_) {}

  // ---- its HTML, without what only takes room
  let html = "";
  const tag = () => { const c = el.cloneNode(false); tidy(c); return c.outerHTML.replace(/<\/[^>]*>$/, ""); };
  const tidy = (e) => { if (e.matches('input[type="password"],input[type="hidden"]')) e.removeAttribute("value"); for (const a of [...e.attributes]) if (a.value.length > 200) e.setAttribute(a.name, a.value.slice(0, 80) + "…"); };
  try {
    if (el.getElementsByTagName("*").length > 3000) html = tag() + "…";
    else {
      const c = el.cloneNode(true);
      for (const e of c.querySelectorAll("script,style,noscript")) e.remove();
      for (const e of c.querySelectorAll("svg")) e.replaceChildren(); if (c.tagName === "svg") c.replaceChildren();
      tidy(c); for (const e of c.querySelectorAll("*")) tidy(e);
      html = c.outerHTML.replace(/\n\s*\n+/g, "\n");
    }
  } catch (_) {}

  // ---- the styles that say something
  const s = getComputedStyle(el), styles = [];
  const dull = /^(none|normal|auto|0px|static|visible|start|stretch|nowrap|row|0px 0px 0px 0px|rgba\(0, 0, 0, 0\)|0px none .*|)$/;
  for (const p of ["display", "position", "color", "background-color", "background-image", "font-family", "font-size", "font-weight", "line-height", "letter-spacing", "text-align", "padding", "margin", "border", "border-radius",
    "box-shadow", "gap", "flex-direction", "flex-wrap", "align-items", "justify-content", "grid-template-columns", "overflow", "z-index", "transform", "opacity"]) {
    const v = s.getPropertyValue(p); if (!dull.test(v) && !(p === "opacity" && v === "1") && !(p === "display" && v === "block")) styles.push(p + ": " + cut(v, 120));
  }
  return {
    label: cut(el.getAttribute("aria-label") || el.getAttribute("alt") || el.getAttribute("placeholder") || "", 120), role: cut(el.getAttribute("role") || "", 40), tag: el.tagName.toLowerCase(),
    text: cut((el.innerText || "").replace(/\s+/g, " ").trim(), 300), framework, components: names, source, built,
    rect: [r.left, r.top, r.width, r.height].map((n) => Math.round(n)), window: [innerWidth, innerHeight], html: cut(html, 40000), styles, title: cut(document.title, 200),
  };
}
