// Finds the list on a page (posts, products, listings) and hides items of it. It runs beside the page's own scripts, only after somebody
// asked for a filter. Styles are set one by one, because a page's security policy can forbid style sheets.
globalThis.valerieList ??= (() => {
  const SKIP = 'NAV,HEADER,FOOTER,ASIDE,DIALOG,SCRIPT,STYLE,NOSCRIPT,TEMPLATE,SVG,IFRAME,SELECT,BUTTON'.split(',');
  const MONEY = /[$€£]\s?\d/;
  let kind = null, after = 0, next = 1, shown = false;
  const known = new WeakMap(), all = new Map();

  const sign = e => {
    if (!e) return '';
    const c = [...e.classList].filter(c => !/\d{3}|^(active|selected|first|last|odd|even|visited|is-.*)$/i.test(c)).sort().slice(0, 3);
    return e.localName + (c.length ? '.' + c.join('.') : '');
  };
  const key = e => sign(e.parentElement?.parentElement) + '>' + sign(e.parentElement) + '>' + sign(e);
  const middle = a => a.sort((x, y) => x - y)[a.length >> 1];

  const groups = () => {
    const found = new Map();
    let seen = 0;
    const walk = e => {
      for (const c of e.children) {
        if (++seen > 25000) return;
        if (SKIP.includes(c.tagName.toUpperCase()) || ['navigation', 'dialog', 'banner', 'contentinfo'].includes(c.getAttribute('role'))) continue;
        const n = c.textContent.length;
        if (n < 12) continue;
        if (c.childElementCount || c.localName === 'li') {
          const k = key(c);
          found.has(k) ? found.get(k).push(c) : found.set(k, [c]);
        }
        walk(c);
      }
    };
    if (document.body) walk(document.body);
    return found;
  };

  const find = () => {
    let best = null, most = 0;
    for (const [k, list] of groups()) {
      if (list.length < 4) continue;
      let area = 0, links = 0;
      const lengths = [], texts = new Set();
      for (const e of list) {
        const r = e.getBoundingClientRect();
        if (r.width < 90 || r.height < 16) continue;
        const t = e.textContent.replace(/\s+/g, ' ').trim();
        area += r.width * r.height;
        lengths.push(t.length);
        texts.add(t.slice(0, 200));
        if (e.localName === 'a' || e.querySelector('a[href]') || e.closest('a[href]')) links++;
      }
      const n = lengths.length;
      if (n < 4 || texts.size < n * 0.7) continue;
      const m = middle(lengths);
      if (m > 1800) continue;
      const score = area * Math.log2(n + 1) * Math.min(1, m / 40) * (links > n / 2 ? 1 : 0.3);
      if (score > most) [most, best] = [score, k];
    }
    kind = best;
    after = 0;
    if (!best) return;
    // On some sites an item is a row and the rows after it, up to the next item (Hacker News).
    const gaps = [], list = items();
    for (let i = 0; i + 1 < list.length && gaps.length < 40; i++) {
      let n = 0, s = list[i].nextElementSibling;
      while (s && s !== list[i + 1] && n < 5) { n++; s = s.nextElementSibling; }
      if (s === list[i + 1]) gaps.push(n);
    }
    const g = gaps.length ? middle(gaps) : 0;
    if (g < 4) after = g;
  };

  const items = () => {
    if (!kind) return [];
    const last = kind.split('>').pop();
    return [...document.querySelectorAll(CSS.escape(last.split('.')[0]) + last.split('.').slice(1).map(c => '.' + CSS.escape(c)).join(''))].filter(e => key(e) === kind);
  };

  const parts = e => {
    const out = [e];
    for (let s = e.nextElementSibling; s && out.length <= after && key(s) !== kind; s = s.nextElementSibling) out.push(s);
    return out;
  };
  const words = els => els.flatMap(e => e.innerText.split('\n')).map(l => l.replace(/\s+/g, ' ').trim()).filter(l => /[\p{L}\p{N}]/u.test(l)).join(' · ');

  const set = (it, how) => {
    for (const p of it.parts) {
      if (!it.old.has(p)) it.old.set(p, ['display', 'opacity', 'transition'].map(n => [n, p.style.getPropertyValue(n), p.style.getPropertyPriority(n)]));
      if (how === 'back') { for (const [n, v, i] of it.old.get(p)) v ? p.style.setProperty(n, v, i) : p.style.removeProperty(n); }
      if (how === 'fade') { p.style.setProperty('transition', 'opacity .18s', 'important'); p.style.setProperty('opacity', '0', 'important'); }
      if (how === 'gone') p.style.setProperty('display', 'none', 'important');
      if (how === 'dim') { for (const [n, v, i] of it.old.get(p)) v ? p.style.setProperty(n, v, i) : p.style.removeProperty(n); p.style.setProperty('opacity', '.4', 'important'); }
    }
  };

  const count = () => [String([...all.values()].filter(it => it.hidden).length)];

  const list = {
    /// How many items there are, and whether they have prices.
    look() {
      find();
      const list = items();
      const priced = list.slice(0, 30).filter(e => MONEY.test(e.textContent)).length;
      return [String(list.length), priced > Math.min(30, list.length) / 2 ? 'priced' : ''];
    },
    /// Up to `count` items that nobody judged yet, from what's on screen to a little further down, as "number\nwords".
    take(count) {
      const list = items(), tall = innerHeight;
      if (!list.length) { find(); }
      const out = [];
      for (const e of items()) {
        let it = known.get(e);
        // Long lists use the same element again for another item.
        if (it && it.raw !== e.textContent && !it.words.startsWith(words(it.parts).slice(0, 40))) {
          set(it, 'back');
          all.delete(it.id);
          known.delete(e);
          it = null;
        }
        if (it) continue;
        const r = e.getBoundingClientRect();
        if (r.bottom < -tall / 2 || r.top > tall * 2.5 || r.height < 1) continue;
        const p = parts(e), text = words(p);
        if (!text) continue;
        it = { id: next++, parts: p, words: text, raw: e.textContent, old: new Map(), hidden: false };
        known.set(e, it);
        all.set(it.id, it);
        out.push(it.id + '\n' + text.slice(0, 280));
        if (out.length >= count) break;
      }
      return out;
    },
    /// Returns how many are hidden now.
    async hide(ids) {
      const go = ids.map(i => all.get(i)).filter(Boolean);
      for (const it of go) { it.hidden = true; set(it, shown ? 'dim' : 'fade'); }
      if (shown || !go.length) return count();
      if (document.visibilityState === 'visible') await new Promise(r => setTimeout(r, 200));
      const above = go.filter(it => it.parts[0].getBoundingClientRect().bottom < 0);
      const anchor = [...all.values()].find(it => !it.hidden && it.parts[0].isConnected && it.parts[0].getBoundingClientRect().bottom > 0)?.parts[0];
      const was = anchor?.getBoundingClientRect().top;
      for (const it of above) set(it, 'gone');
      // What you're reading stays where it is when something above it goes.
      if (anchor && above.length) scrollBy({ top: anchor.getBoundingClientRect().top - was, behavior: 'instant' });
      for (const it of go) if (!shown && it.hidden) set(it, 'gone');
      return count();
    },
    show(on) {
      shown = on;
      for (const it of all.values()) if (it.hidden) set(it, on ? 'dim' : 'gone');
      return [];
    },
    end() {
      for (const it of all.values()) set(it, 'back');
      all.clear();
      delete globalThis.valerieList;
      return [];
    },
  };
  // Back can bring this page as it was left, when nobody filters it any more.
  addEventListener('pagehide', () => { if (globalThis.valerieList === list) list.end(); }, { once: true });
  return list;
})();
