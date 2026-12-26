//! Reading many pages fast, the way Firecrawl Local does: a hidden tab on each site fetches its pages in parallel, with
//! the user's logins, and each one becomes Markdown from its markup alone, so its scripts never run. Pages that need
//! JavaScript, or that a site won't hand to a plain fetch, load in a tab of their own. Also the Firecrawl v2 API, so
//! scripts written for Firecrawl run against Valerie unchanged.
use crate::app::UserEvent;
use crate::mcp;
use serde_json::{json, Value};
use std::collections::{HashSet, VecDeque};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Instant;
use tao::event_loop::EventLoopProxy;

/// What a crawl or batch reads and how.
pub struct Opts {
    pub limit: usize,
    pub max_depth: usize,
    pub include: Vec<String>,
    pub exclude: Vec<String>,
    pub entire_domain: bool,
    pub subdomains: bool,
    pub sitemap: bool,
    pub robots: bool,
    pub logins: bool,
    pub at_once: usize,
    pub main_only: bool,
    /// auto (fast, a tab when needed) | always (every page in a tab) | never (fast only).
    pub browser: String,
    pub raw_html: bool,
}

impl Opts {
    /// From a tool's arguments or a Firecrawl request (either spelling), with the settings as defaults.
    pub fn from(a: &Value) -> Opts {
        let c = crate::config::Config::load().unwrap_or_else(|_| crate::config::Config::defaults()).mcp;
        let pick = |keys: &[&str]| keys.iter().map(|k| &a[*k]).find(|v| !v.is_null()).cloned().unwrap_or(Value::Null);
        let scrape = &a["scrapeOptions"];
        Opts {
            limit: pick(&["limit"]).as_u64().unwrap_or(100).clamp(1, 5000) as usize,
            max_depth: pick(&["max_depth", "maxDiscoveryDepth", "maxDepth"]).as_u64().unwrap_or(10) as usize,
            include: strings(&pick(&["include", "includePaths"])),
            exclude: strings(&pick(&["exclude", "excludePaths"])),
            entire_domain: pick(&["entire_domain", "crawlEntireDomain"]) == true,
            subdomains: pick(&["subdomains", "allowSubdomains"]) == true,
            sitemap: !matches!(pick(&["sitemap"]), Value::Bool(false)) && pick(&["sitemap"]) != "skip",
            // robots.txt is for crawls; a list of pages someone asked for is read like a browser would.
            robots: c.crawl_follows_robots && pick(&["ignore_robots", "ignoreRobotsTxt"]) != true && pick(&["urls"]).is_null(),
            logins: c.crawl_with_logins,
            at_once: pick(&["pages_at_once", "maxConcurrency"]).as_u64().map_or(c.crawl_pages_at_once, |n| n as usize).clamp(1, 32),
            main_only: pick(&["main_only", "onlyMainContent"]) != false && scrape["onlyMainContent"] != false,
            browser: pick(&["browser"]).as_str().filter(|b| ["auto", "always", "never"].contains(b)).unwrap_or("auto").to_string(),
            raw_html: wants(a, "rawHtml") || wants(a, "html"),
        }
    }
}

/// How a crawl or batch went.
#[derive(Default)]
pub struct Outcome {
    pub pages: usize,
    pub in_tabs: usize,
    pub failed: Vec<Value>,
    pub robots_blocked: Vec<String>,
    pub stopped: bool,
    pub secs: f64,
}

fn strings(v: &Value) -> Vec<String> {
    match v {
        Value::Array(s) => s.iter().filter_map(|x| x.as_str().map(|x| x.trim().to_string())).filter(|x| !x.is_empty()).collect(),
        Value::String(s) if !s.trim().is_empty() => vec![s.trim().to_string()],
        _ => vec![],
    }
}

/// Whether a Firecrawl request asks for this format (formats are names or { type } objects, top level or in scrapeOptions).
fn wants(a: &Value, format: &str) -> bool {
    [&a["formats"], &a["scrapeOptions"]["formats"]].iter().flat_map(|f| f.as_array().into_iter().flatten()).any(|f| f == format || f["type"] == format)
}

fn origin(u: &str) -> String {
    url::Url::parse(u).map(|u| u.origin().ascii_serialization()).unwrap_or_default()
}

/// An address as a crawl tells pages apart: without its #part or a closing slash.
fn page_key(u: &str) -> String {
    u.split('#').next().unwrap_or(u).trim_end_matches('/').to_string()
}

/// robots.txt rules for Valerie (a group naming valerie, else the one for every robot): (allow, pattern).
fn robots_rules(txt: &str) -> Vec<(bool, String)> {
    let (mut groups, mut agents, mut rules, mut in_rules): (Vec<(Vec<String>, Vec<(bool, String)>)>, Vec<String>, Vec<(bool, String)>, bool) = (vec![], vec![], vec![], false);
    for line in txt.lines() {
        let line = line.split('#').next().unwrap_or("").trim();
        let Some((k, v)) = line.split_once(':') else { continue };
        let (k, v) = (k.trim().to_ascii_lowercase(), v.trim().to_string());
        match k.as_str() {
            "user-agent" => {
                if in_rules {
                    groups.push((std::mem::take(&mut agents), std::mem::take(&mut rules)));
                    in_rules = false;
                }
                agents.push(v.to_ascii_lowercase());
            }
            "allow" | "disallow" => {
                in_rules = true;
                if !v.is_empty() {
                    rules.push((k == "allow", v));
                }
            }
            _ => {}
        }
    }
    groups.push((agents, rules));
    let named = groups.iter().find(|(a, _)| a.iter().any(|a| a.contains("valerie")));
    named.or_else(|| groups.iter().find(|(a, _)| a.iter().any(|a| a == "*"))).map(|(_, r)| r.clone()).unwrap_or_default()
}

/// Whether robots.txt lets Valerie read `path` (with its query): the longest matching rule wins, allow on a tie.
fn robots_allow(rules: &[(bool, String)], path: &str) -> bool {
    let mut best: Option<(usize, bool)> = None;
    for (allow, pat) in rules {
        if pattern_matches(pat, path) && best.is_none_or(|(len, a)| pat.len() > len || (pat.len() == len && *allow && !a)) {
            best = Some((pat.len(), *allow));
        }
    }
    best.is_none_or(|(_, allow)| allow)
}

/// A robots.txt pattern: * matches anything, a closing $ anchors the end, otherwise it matches the start of the path.
fn pattern_matches(pat: &str, path: &str) -> bool {
    let glob = match pat.strip_suffix('$') { Some(p) => p.to_string(), None => format!("{pat}*") };
    let (p, s) = (glob.as_bytes(), path.as_bytes());
    let (mut pi, mut si, mut star, mut mark) = (0, 0, None, 0);
    while si < s.len() {
        if pi < p.len() && p[pi] != b'*' && p[pi] == s[si] {
            pi += 1;
            si += 1;
        } else if pi < p.len() && p[pi] == b'*' {
            star = Some(pi);
            mark = si;
            pi += 1;
        } else if let Some(st) = star {
            pi = st + 1;
            mark += 1;
            si = mark;
        } else {
            return false;
        }
    }
    while pi < p.len() && p[pi] == b'*' {
        pi += 1;
    }
    pi == p.len()
}

const BULK_JS: &str = r#"
window.__vgBulk = (() => {
  const SKIP_EXT = /\.(png|jpe?g|gif|webp|avif|svg|ico|bmp|tiff?|css|js|mjs|map|zip|gz|tgz|bz2|xz|tar|rar|7z|dmg|exe|msi|pkg|deb|rpm|apk|iso|mp4|m4v|mov|avi|mkv|webm|mp3|m4a|wav|flac|ogg|woff2?|ttf|otf|eot|rss|atom)$/i;
  const rx = (list, what) => (list || []).map((r) => { try { return new RegExp(r); } catch (e) { throw new Error(what + ' pattern ' + r + " isn't a regular expression: " + e.message); } });
  const bare = (h) => h.replace(/^www\./, '');
  // Addresses a crawl may follow: the same site (or its subdomains), under the start folder unless it's the whole site,
  // matching include and not exclude (regular expressions on the path and query).
  const keep = (list, s) => {
    const inc = rx(s.include, 'include'), exc = rx(s.exclude, 'exclude'), seen = new Set(), out = [];
    for (const raw of list) {
      let u; try { u = new URL(raw, location.href); } catch (e) { continue; }
      if (!/^https?:$/.test(u.protocol)) continue;
      const h = bare(u.hostname), base = bare(s.host);
      if (h !== base && !(s.subdomains && h.endsWith('.' + base))) continue;
      if (!s.entire && !(u.pathname.startsWith(s.under) || u.pathname + '/' === s.under)) continue;
      if (SKIP_EXT.test(u.pathname)) continue;
      const p = u.pathname + u.search;
      if (inc.length && !inc.some((r) => r.test(p))) continue;
      if (exc.some((r) => r.test(p))) continue;
      u.hash = '';
      if (!seen.has(u.href)) { seen.add(u.href); out.push(u.href); }
    }
    return out;
  };
  // The site's sitemaps (named in robots.txt, else /sitemap.xml), followed through sitemap indexes.
  const sitemap = async (s, max) => {
    const found = [], queue = [], done = new Set();
    try { const r = await fetch('/robots.txt'); if (r.ok) for (const m of (await r.text()).matchAll(/^\s*sitemap:\s*(\S+)/gim)) queue.push(m[1]); } catch (e) {}
    if (!queue.length) queue.push(location.origin + '/sitemap.xml');
    while (queue.length && found.length < max * 3 && done.size < 30) {
      const u = queue.shift(); if (done.has(u)) continue; done.add(u);
      let x; try { const r = await fetch(u); if (!r.ok) continue; x = new DOMParser().parseFromString(await r.text(), 'application/xml'); } catch (e) { continue; }
      for (const l of x.querySelectorAll('sitemap > loc')) queue.push(l.textContent.trim());
      for (const l of x.querySelectorAll('url > loc')) found.push(l.textContent.trim());
    }
    return keep(found, s).slice(0, max);
  };
  const one = async (u, o) => {
    const ctl = new AbortController(), timer = setTimeout(() => ctl.abort(), o.timeout || 20000);
    try {
      const r = await fetch(u, { credentials: o.logins ? 'include' : 'omit', signal: ctl.signal });
      const type = r.headers.get('content-type') || '';
      if (!/html/i.test(type)) return { url: u, final: r.url, status: r.status, browser: true, why: 'not a web page (' + (type.split(';')[0] || 'no type') + ')' };
      return { url: u, final: r.url, status: r.status, html: await r.text() };
    } catch (e) {
      return { url: u, browser: true, why: e.name === 'AbortError' ? 'it took over 20 seconds' : "the site wouldn't hand it to a plain fetch" };
    } finally { clearTimeout(timer); }
  };
  // A fetched page parsed without being drawn: none of its scripts run and nothing more is loaded from the web.
  const convert = (g, o) => {
    try {
      const d = new DOMParser().parseFromString(g.html, 'text/html');
      let at = g.final || g.url;
      const base = d.querySelector('base[href]');
      if (base) { try { at = new URL(base.getAttribute('href'), at).href; } catch (e) {} }
      const page = window.__vgMd({ main_only: o.main_only, links: true, max_chars: 2000000, unrendered: true }, d, { href: at }, () => ({}), { getEntriesByType: () => [] });
      page.url = g.final || g.url; page.requested = g.url; page.status = g.status;
      const lang = d.documentElement.getAttribute('lang'); if (lang) page.language = lang;
      if (o.raw) page.rawHtml = g.html;
      // Words of the page's own: a menu, or the addresses of links and pictures, don't make up for a story that a script writes.
      const own = o.main_only || !d.querySelector('script') ? page : window.__vgMd({ main_only: true, links: false, max_chars: 2000000, unrendered: true }, d, { href: at }, () => ({}), { getEntriesByType: () => [] });
      const text = (own.content || '').replace(/!\[[^\]]*\]\([^)]*\)/g, '').replace(/\]\([^)]*\)/g, ']').trim().length;
      if (text < 200 && (d.querySelector('script[src]') || /enable javascript|requires? javascript|javascript is (disabled|required)/i.test(g.html.slice(0, 300000)))) { page.browser = true; page.why = 'it needs JavaScript'; }
      if ([401, 403, 429, 503].includes(g.status) && text < 2000) { page.browser = true; page.why = 'the site answered ' + g.status + ' to a plain fetch'; }
      return page;
    } catch (e) { return { url: g.url, browser: true, why: "it couldn't be read without a browser" }; }
  };
  const read = async (urls, o) => {
    const got = await Promise.all(urls.map((u) => one(u, o)));
    const out = [];
    for (const g of got) out.push(g.html == null ? g : convert(g, o));
    return out;
  };
  return { keep, sitemap, read };
})();
"#;

/// Hidden tabs parked on one site (on its robots.txt, which is small) that fetch its pages: the first one always, and up
/// to two helpers while hidden-tab slots are free, so pages are cleaned in parallel (each tab has its own process).
struct Site {
    origin: String,
    tabs: Vec<(Option<i64>, mcp::WebSlot)>,
    rules: Vec<(bool, String)>,
    proxy: EventLoopProxy<UserEvent>,
}

impl Drop for Site {
    fn drop(&mut self) {
        for (tab, _) in &self.tabs {
            let _ = mcp::call(&self.proxy, "web_close", json!({ "tab": tab }));
        }
    }
}

impl Site {
    /// Another tab on the site, ready to fetch.
    fn add_tab(&mut self, slot: mcp::WebSlot) -> Result<Option<i64>, String> {
        let tab = mcp::call(&self.proxy, "web_open", json!({ "url": format!("{}/robots.txt", self.origin) }))?["tab"].as_i64();
        // Closed again (with its slot) if anything below fails.
        self.tabs.push((tab, slot));
        mcp::answered(&self.proxy, tab, &self.origin)?;
        mcp::wait_ready(&self.proxy, tab)?;
        mcp::eval(&self.proxy, tab, &format!("if (!window.__vgBulk) {{\nwindow.__vgMd = function (A, document, location, getComputedStyle, performance) {{\n{}\n}};\n{BULK_JS}\n}}\nreturn true;", mcp::MARKDOWN_JS))?;
        Ok(tab)
    }

    /// Up to `want` tabs, as slots allow.
    fn grow(&mut self, want: usize) {
        while self.tabs.len() < want.min(3) {
            let Some(slot) = mcp::WebSlot::spare(2) else { break };
            if self.add_tab(slot).is_err() {
                break;
            }
        }
    }

    fn first(&self) -> Option<i64> {
        self.tabs.first().and_then(|t| t.0)
    }
}

fn open_site(proxy: &EventLoopProxy<UserEvent>, at: &str, o: &Opts) -> Result<Site, String> {
    let mut site = Site { origin: at.to_string(), tabs: vec![], rules: vec![], proxy: proxy.clone() };
    let tab = site.add_tab(mcp::WebSlot::take())?;
    if o.robots {
        let txt = mcp::eval_for(proxy, tab, "return fetch('/robots.txt').then((r) => r.ok ? r.text() : '').catch(() => '')", 30)?;
        site.rules = robots_rules(txt.as_str().unwrap_or(""));
    }
    Ok(site)
}

/// Tabs of its own that a crawl reads pages in: leaves hidden-tab slots for other agents.
const TABS_AT_ONCE: usize = 4;

/// `f` on every item, `at_once` at a time, with the answers in the items' order.
fn each<T: Sync>(items: &[T], at_once: usize, f: impl Fn(&T) -> Result<Value, String> + Sync) -> Vec<Result<Value, String>> {
    let next = std::sync::atomic::AtomicUsize::new(0);
    let done = std::sync::Mutex::new(items.iter().map(|_| Err("failed".to_string())).collect::<Vec<_>>());
    std::thread::scope(|s| {
        let helpers: Vec<_> = (0..at_once.clamp(1, items.len().max(1))).map(|_| mcp::carry()).map(|whose| s.spawn(|| {
            let whose = whose;
            let _by = whose.on();
            loop {
                let i = next.fetch_add(1, Ordering::Relaxed);
                let Some(item) = items.get(i) else { break };
                let r = f(item);
                done.lock().unwrap_or_else(|e| e.into_inner())[i] = r;
            }
        })).collect();
        // One that panicked loses its own page, not the crawl.
        helpers.into_iter().for_each(|h| drop(h.join()));
    });
    done.into_inner().unwrap_or_else(|e| e.into_inner())
}

/// Crawl from `start` (following its links) or read `urls`, handing each page read to `page` as it comes:
/// { url, requested, title, content (Markdown), links, status, via: "fetch" | "tab", … }.
pub fn run(proxy: &EventLoopProxy<UserEvent>, start: Option<&str>, urls: &[String], o: &Opts, page: &mut dyn FnMut(Value), stop: &dyn Fn() -> bool) -> Result<Outcome, String> {
    let began = Instant::now();
    let config = crate::config::Config::load().unwrap_or_else(|_| crate::config::Config::defaults());
    let mut out = Outcome::default();
    let (mut queue, mut seen): (VecDeque<(String, usize)>, HashSet<String>) = (VecDeque::new(), HashSet::new());
    let scope = match start {
        Some(s) => {
            let u = url::Url::parse(s.trim()).map_err(|_| "give a full address to start from, like https://docs.example.com/guide/".to_string())?;
            if !matches!(u.scheme(), "http" | "https") {
                return Err("crawls start from an http(s) address".into());
            }
            // "/docs/intro.html" → "/docs/"; "/docs/api" → "/docs/api".
            let p = u.path();
            let last = p.rsplit('/').next().unwrap_or("");
            let under = if last.contains('.') { p[..p.len() - last.len()].to_string() } else { p.to_string() };
            queue.push_back((u.to_string(), 0));
            seen.insert(page_key(u.as_str()));
            Some(json!({ "host": u.host_str().unwrap_or(""), "under": under, "entire": o.entire_domain, "subdomains": o.subdomains, "include": o.include, "exclude": o.exclude }))
        }
        None => {
            // A site's pages together, so each site's tabs open once.
            let mut list: Vec<&String> = urls.iter().collect();
            list.sort_by_key(|u| origin(u));
            for u in list {
                if seen.insert(page_key(u)) {
                    queue.push_back((u.clone(), 0));
                }
            }
            None
        }
    };
    let mut site: Option<Site> = None;
    let (mut sent, mut sitemap_read) = (0usize, false);
    while !queue.is_empty() && sent < o.limit {
        if stop() {
            out.stopped = true;
            break;
        }
        // The next pages from the same site as the first one waiting.
        let at = origin(&queue[0].0);
        let mut batch = vec![];
        let mut rest = VecDeque::new();
        while let Some((u, d)) = queue.pop_front() {
            if batch.len() < o.at_once * 3 && sent + batch.len() < o.limit && origin(&u) == at { batch.push((u, d)) } else { rest.push_back((u, d)) }
        }
        queue = rest;
        batch.retain(|(u, _)| match mcp::site_refused(u, &config.mcp).or_else(|| (!u.starts_with("http")).then(|| "not a web address".to_string())) {
            Some(why) => {
                out.failed.push(json!({ "url": u, "error": why }));
                false
            }
            None => true,
        });
        if batch.is_empty() {
            continue;
        }
        if site.as_ref().is_none_or(|s| s.origin != at) {
            site = None;
            match open_site(proxy, &at, o) {
                Ok(s) => site = Some(s),
                Err(e) => {
                    out.failed.extend(batch.iter().map(|(u, _)| json!({ "url": u, "error": format!("couldn't open the site: {e}") })));
                    continue;
                }
            }
        }
        let Some(site) = site.as_mut() else { continue };
        if let (Some(scope), true, false) = (&scope, o.sitemap, sitemap_read) {
            sitemap_read = true;
            let found = mcp::eval_for(proxy, site.first(), &format!("return __vgBulk.sitemap({scope}, {})", o.limit), 60)?;
            for u in found.as_array().into_iter().flatten().filter_map(Value::as_str) {
                if seen.insert(page_key(u)) {
                    queue.push_back((u.to_string(), 1));
                }
            }
        }
        if o.robots {
            batch.retain(|(u, _)| {
                let path = url::Url::parse(u).map(|x| format!("{}{}", x.path(), x.query().map(|q| format!("?{q}")).unwrap_or_default())).unwrap_or_default();
                let ok = robots_allow(&site.rules, &path);
                if !ok {
                    out.robots_blocked.push(u.clone());
                }
                ok
            });
        }
        sent += batch.len();
        let mut read: Vec<(Value, usize)> = vec![];
        let mut in_tab: Vec<(String, usize, String)> = vec![];
        if o.browser == "always" {
            in_tab = batch.iter().map(|(u, d)| (u.clone(), *d, String::new())).collect();
        } else {
            site.grow(batch.len().div_ceil(o.at_once));
            let opts = json!({ "logins": o.logins, "main_only": o.main_only, "raw": o.raw_html });
            let share = batch.len().div_ceil(site.tabs.len().max(1));
            let tabs: Vec<Option<i64>> = site.tabs.iter().map(|t| t.0).collect();
            let parts: Vec<Result<Value, String>> = std::thread::scope(|s| {
                let jobs: Vec<_> = batch.chunks(share.max(1)).zip(&tabs).map(|(part, tab)| {
                    let list: Vec<&String> = part.iter().map(|(u, _)| u).collect();
                    let script = format!("return __vgBulk.read({}, {opts})", json!(list));
                    let whose = mcp::carry();
                    s.spawn(move || {
                        let _by = whose.on();
                        mcp::eval_for(proxy, *tab, &script, 240)
                    })
                }).collect();
                jobs.into_iter().map(|j| j.join().unwrap_or_else(|_| Err("failed".into()))).collect()
            });
            let mut got = vec![];
            for p in parts {
                got.extend(p?.as_array().cloned().unwrap_or_default());
            }
            for (p, (u, d)) in got.into_iter().zip(&batch) {
                if p["browser"] == true {
                    let why = p["why"].as_str().unwrap_or("").to_string();
                    if o.browser == "never" {
                        out.failed.push(json!({ "url": u, "error": format!("not read: {why}") }));
                    } else {
                        in_tab.push((u.clone(), *d, why));
                    }
                } else {
                    read.push((p, *d));
                }
            }
        }
        // Pages that need a browser: a few tabs at once, the next as soon as one is free.
        let read_in_tab = |(u, _, _): &(String, usize, String)| mcp::fetch_one(proxy, u, &json!({ "links": true, "main_only": o.main_only, "max_chars": 2_000_000, "format": "markdown" }));
        for (r, (u, d, why)) in each(&in_tab, o.at_once.min(TABS_AT_ONCE), read_in_tab).into_iter().zip(&in_tab) {
            match r {
                Ok(mut p) if p["blocked"].is_null() => {
                    p["requested"] = json!(u);
                    p["via"] = json!("tab");
                    if !why.is_empty() {
                        p["why_tab"] = json!(why);
                    }
                    out.in_tabs += 1;
                    read.push((p, *d));
                }
                Ok(p) => {
                    // Nobody will hand this tab to a person here, so it doesn't wait for ask_user.
                    if p["tab"].is_i64() {
                        let _ = mcp::call(proxy, "web_close", json!({ "tab": p["tab"] }));
                    }
                    out.failed.push(json!({ "url": u, "error": format!("the page wanted a person ({})", p["blocked"].as_str().unwrap_or("")) }))
                }
                Err(e) => out.failed.push(json!({ "url": u, "error": e })),
            }
        }
        // The links worth following from each page (only in a crawl, and only so deep).
        if let Some(scope) = &scope {
            let lists: Vec<Vec<&str>> = read.iter().map(|(p, d)| if *d < o.max_depth { p["links"].as_array().into_iter().flatten().filter_map(|l| l["url"].as_str().or(l.as_str())).collect() } else { vec![] }).collect();
            let kept = mcp::eval_for(proxy, site.first(), &format!("return {}.map((l) => __vgBulk.keep(l, {scope}))", json!(lists)), 60)?;
            for (links, (_, d)) in kept.as_array().into_iter().flatten().zip(&read) {
                for u in links.as_array().into_iter().flatten().filter_map(Value::as_str) {
                    if seen.insert(page_key(u)) {
                        queue.push_back((u.to_string(), d + 1));
                    }
                }
            }
        }
        for (mut p, _) in read {
            if p["via"].is_null() {
                p["via"] = json!("fetch");
            }
            out.pages += 1;
            page(p);
        }
    }
    out.secs = began.elapsed().as_secs_f64();
    Ok(out)
}

/// A file name for a page saved by a crawl: its path, made safe, unique in `taken`.
fn file_name(url: &str, first_host: &str, taken: &mut HashSet<String>) -> String {
    let u = url::Url::parse(url).ok();
    let host = u.as_ref().and_then(|u| u.host_str()).unwrap_or("page").to_string();
    let mut base: String = u.as_ref().map(|u| format!("{}{}", u.path(), u.query().map(|q| format!("-{q}")).unwrap_or_default())).unwrap_or_default()
        .trim_matches('/').trim_end_matches(".html").trim_end_matches(".htm")
        .chars().map(|c| if c.is_alphanumeric() || c == '.' || c == '-' || c == '_' { c } else { '-' }).collect();
    if base.is_empty() {
        base = "index".into();
    }
    if host != first_host {
        base = format!("{host}-{base}");
    }
    let base: String = base.chars().take(120).collect();
    let mut name = format!("{base}.md");
    let mut n = 2;
    while !taken.insert(name.clone()) {
        name = format!("{base}-{n}.md");
        n += 1;
    }
    name
}

/// The crawl tool: crawl from url or read urls, saving files when asked, and say how it went.
pub fn tool(proxy: &EventLoopProxy<UserEvent>, a: &Value) -> Result<Value, String> {
    let start = a["url"].as_str().map(str::trim).filter(|u| !u.is_empty());
    let urls = strings(&a["urls"]);
    match (start, urls.len()) {
        (Some(_), 0) | (None, 1..=1000) => {}
        (None, 0) => return Err("give url (a site to crawl, following its links) or urls (a list of pages to read)".into()),
        (None, _) => return Err("urls takes up to 1000 pages at a time".into()),
        (Some(_), _) => return Err("give url or urls, not both".into()),
    }
    let o = Opts::from(a);
    let save = a["save_to"].as_str().filter(|p| !p.trim().is_empty()).map(|p| {
        let p = PathBuf::from(p.strip_prefix("~/").map(|r| dirs::home_dir().unwrap_or_default().join(r)).unwrap_or_else(|| PathBuf::from(p)));
        if p.is_absolute() { p } else { dirs::download_dir().unwrap_or_else(std::env::temp_dir).join(p) }
    });
    if let Some(dir) = &save {
        std::fs::create_dir_all(dir).map_err(|e| format!("couldn't make {}: {e}", dir.display()))?;
    }
    let focus = a["focus"].as_str().unwrap_or("").trim().to_string();
    let fine = a["highlights"] == true;
    let per = a["max_chars"].as_u64().unwrap_or(if save.is_some() && focus.is_empty() { 0 } else { 3000 }) as usize;
    let first_host = start.or(urls.first().map(String::as_str)).and_then(|u| url::Url::parse(u).ok()).and_then(|u| u.host_str().map(str::to_string)).unwrap_or_default();
    let (mut shown, mut index, mut taken, mut used, mut write_error) = (vec![], vec![], HashSet::new(), 0usize, None);
    let outcome = run(proxy, start, &urls, &o, &mut |mut p| {
        let url = p["url"].as_str().unwrap_or("").to_string();
        let title = p["title"].as_str().unwrap_or("").to_string();
        let mut entry = json!({ "url": url, "title": title, "via": p["via"] });
        if let Some(dir) = &save {
            let name = file_name(&url, &first_host, &mut taken);
            let body = format!("---\nurl: {url}\ntitle: {}\n---\n\n{}\n", title.replace('\n', " "), p["content"].as_str().unwrap_or(""));
            if let Err(e) = std::fs::write(dir.join(&name), body) {
                write_error.get_or_insert(format!("couldn't write {name}: {e}"));
            }
            entry["file"] = json!(name);
        }
        index.push(entry);
        if per > 0 && used < 60_000 {
            if focus.is_empty() {
                let text = p["content"].as_str().unwrap_or("");
                let cut: String = text.chars().take(per).collect();
                p["content"] = json!(if cut.len() < text.len() { format!("{cut}…") } else { cut });
            } else {
                mcp::keep_focus(&mut p, &focus, per, fine);
            }
            used += p["content"].as_str().map_or(0, str::len);
            shown.push(p);
        }
    }, &mcp::cancelled)?;
    if let Some(e) = write_error {
        return Err(e);
    }
    if let Some(dir) = &save {
        std::fs::write(dir.join("index.json"), serde_json::to_string_pretty(&index).unwrap_or_default()).map_err(|e| format!("couldn't write index.json: {e}"))?;
    }
    let mut say = format!("Read {} pages in {:.1} s ({} straight from the site, {} in a browser tab)", outcome.pages, outcome.secs, outcome.pages - outcome.in_tabs, outcome.in_tabs);
    if !outcome.failed.is_empty() {
        say.push_str(&format!("; {} failed", outcome.failed.len()));
    }
    if !outcome.robots_blocked.is_empty() {
        say.push_str(&format!("; {} left out because the site's robots.txt asks robots not to read them (ignore_robots: true reads them)", outcome.robots_blocked.len()));
    }
    say.push('.');
    if outcome.stopped {
        say.push_str(" Stopped early: the call was cancelled.");
    }
    if let Some(dir) = &save {
        say.push_str(&format!("\nSaved to {}: one Markdown file per page, and index.json lists them.", dir.display()));
    }
    for f in outcome.failed.iter().take(20) {
        say.push_str(&format!("\nfailed: {} ({})", f["url"].as_str().unwrap_or(""), f["error"].as_str().unwrap_or("")));
    }
    if shown.is_empty() {
        say.push('\n');
        for e in index.iter().take(300) {
            say.push_str(&format!("\n- {} — {}{}", e["title"].as_str().unwrap_or(""), e["url"].as_str().unwrap_or(""), e["file"].as_str().map(|f| format!(" ({f})")).unwrap_or_default()));
        }
    } else {
        for p in &shown {
            say.push_str(&format!("\n\n## {}\n{}\n\n{}", p["title"].as_str().unwrap_or(""), p["url"].as_str().unwrap_or(""), p["content"].as_str().unwrap_or("")));
        }
        if shown.len() < index.len() {
            say.push_str(&format!("\n\n(Only the first {} pages are shown here; save_to writes all {} to files.)", shown.len(), index.len()));
        }
    }
    Ok(json!(say))
}

// ---------------------------------------------------------------- the Firecrawl v2 API

/// A crawl or batch scrape started through the Firecrawl API, polled by id.
struct Job {
    id: String,
    kind: &'static str,
    status: &'static str,
    total: usize,
    data: Vec<Value>,
    errors: Vec<Value>,
    robots: Vec<String>,
    error: String,
    cancel: Arc<AtomicBool>,
    created: u64,
}

static JOBS: std::sync::Mutex<Vec<Job>> = std::sync::Mutex::new(Vec::new());

fn iso(s: u64) -> String {
    let (d, t) = crate::log::stamp(s);
    format!("{d}T{t}.000Z")
}

/// A page as a Firecrawl document, in the formats asked for (markdown when none are named).
fn document(p: &Value, a: &Value) -> Value {
    let named = [&a["formats"], &a["scrapeOptions"]["formats"]].iter().any(|f| f.as_array().is_some_and(|f| !f.is_empty()));
    let mut d = json!({ "metadata": {
        "title": p["title"], "description": p["description"], "language": p["language"], "sourceURL": p["requested"].as_str().or(p["url"].as_str()),
        "url": p["url"], "statusCode": p["status"].as_u64().unwrap_or(200), "contentType": "text/html", "publishedTime": p["published"], "author": p["author"],
    } });
    if let Some(m) = d["metadata"].as_object_mut() {
        m.retain(|_, v| !v.is_null());
    }
    if !named || wants(a, "markdown") {
        d["markdown"] = p["content"].clone();
    }
    if wants(a, "links") {
        d["links"] = json!(p["links"].as_array().into_iter().flatten().filter_map(|l| l["url"].as_str().or(l.as_str())).collect::<Vec<_>>());
    }
    for f in ["rawHtml", "html"] {
        if wants(a, f) {
            d[f] = p["rawHtml"].clone();
        }
    }
    let skipped: Vec<&str> = ["summary", "json", "screenshot", "branding", "changeTracking", "images", "audio", "video", "query", "question", "highlights", "product"].into_iter().filter(|f| wants(a, f)).collect();
    if !skipped.is_empty() {
        d["warning"] = json!(format!("Valerie doesn't make the {} format(s) here; use its MCP tools (extract, screenshot, fetch_page) for those", skipped.join(", ")));
    }
    d
}

fn fail(code: u16, why: impl Into<String>) -> (u16, Value) {
    (code, json!({ "success": false, "error": why.into() }))
}

/// One Firecrawl v2 request (`mcp.firecrawl_api`): scrape, crawl, batch scrape, map and search, answered here.
pub fn api(method: &str, path: &str, a: &Value, port: u16, proxy: &EventLoopProxy<UserEvent>) -> (u16, Value) {
    let config = crate::config::Config::load().unwrap_or_else(|_| crate::config::Config::defaults());
    let refused = |u: &str| mcp::site_refused(u, &config.mcp);
    let parts: Vec<&str> = path.trim_matches('/').split('/').collect();
    match (method, parts.as_slice()) {
        ("GET", ["health"]) => (200, json!({ "status": "ok" })),
        ("POST", ["v2", "scrape"]) => {
            let Some(url) = a["url"].as_str().filter(|u| u.starts_with("http")) else { return fail(400, "url is required (an http(s) address)") };
            if let Some(why) = refused(url) {
                return fail(403, why);
            }
            let main = a["onlyMainContent"] != false;
            let mut p = match mcp::fetch_one(proxy, url, &json!({ "links": wants(a, "links"), "main_only": main, "max_chars": 2_000_000 })) {
                Ok(p) => p,
                Err(e) => return fail(500, e),
            };
            p["requested"] = json!(url);
            if p["tab"].is_i64() {
                let _ = mcp::call(proxy, "web_close", json!({ "tab": p["tab"] }));
            }
            if wants(a, "html") || wants(a, "rawHtml") {
                p["rawHtml"] = mcp::fetch_one(proxy, url, &json!({ "format": "html", "main_only": false, "max_chars": 20_000_000 })).map(|h| h["content"].clone()).unwrap_or(Value::Null);
            }
            (200, json!({ "success": true, "data": document(&p, a) }))
        }
        ("POST", ["v2", kind @ "crawl"] | ["v2", kind @ "batch", "scrape"]) => {
            let crawl = *kind == "crawl";
            let (start, urls) = if crawl {
                match a["url"].as_str().filter(|u| u.starts_with("http")) {
                    Some(u) => (Some(u.to_string()), vec![]),
                    None => return fail(400, "url is required (an http(s) address)"),
                }
            } else {
                let urls = strings(&a["urls"]);
                if urls.is_empty() {
                    return fail(400, "urls is required (a list of http(s) addresses)");
                }
                (None, urls)
            };
            let id = mcp::random_hex()[..32].to_string();
            let cancel = Arc::new(AtomicBool::new(false));
            {
                let mut jobs = JOBS.lock().unwrap_or_else(|e| e.into_inner());
                let now = crate::state::now();
                jobs.retain(|j| j.status == "scraping" || now.saturating_sub(j.created) < 3600);
                jobs.push(Job { id: id.clone(), kind: if crawl { "crawl" } else { "batch/scrape" }, status: "scraping", total: urls.len(), data: vec![], errors: vec![],
                    robots: vec![], error: String::new(), cancel: cancel.clone(), created: now });
            }
            let (a, proxy, job) = (a.clone(), proxy.clone(), id.clone());
            let (whose, work) = mcp::carry().lasting(cancel.clone(), &proxy);
            std::thread::spawn(move || {
                let _work = work;
                let _by = whose.on();
                let mut o = Opts::from(&a);
                if !crawl {
                    o.limit = urls.len();
                }
                let stop = || cancel.load(Ordering::Relaxed);
                let with = |f: &mut dyn FnMut(&mut Job)| {
                    if let Some(j) = JOBS.lock().unwrap_or_else(|e| e.into_inner()).iter_mut().find(|j| j.id == job) {
                        f(j);
                    }
                };
                let done = run(&proxy, start.as_deref(), &urls, &o, &mut |p| {
                    let d = document(&p, &a);
                    with(&mut |j| j.data.push(d.clone()));
                }, &stop);
                with(&mut |j| {
                    match &done {
                        Ok(out) => {
                            j.status = if out.stopped { "cancelled" } else { "completed" };
                            j.errors = out.failed.clone();
                            j.robots = out.robots_blocked.clone();
                        }
                        Err(e) => {
                            j.status = "failed";
                            j.error = e.clone();
                        }
                    }
                    j.total = j.total.max(j.data.len());
                });
            });
            let path = if crawl { "crawl" } else { "batch/scrape" };
            (200, json!({ "success": true, "id": id, "url": format!("http://127.0.0.1:{port}/v2/{path}/{id}"), "invalidURLs": [] }))
        }
        ("GET" | "DELETE", ["v2", "crawl", id] | ["v2", "batch", "scrape", id] | ["v2", "crawl", id, "errors"] | ["v2", "batch", "scrape", id, "errors"]) => {
            let mut jobs = JOBS.lock().unwrap_or_else(|e| e.into_inner());
            let Some(j) = jobs.iter_mut().find(|j| j.id == *id) else { return fail(404, "no job with that id (jobs are kept for an hour)") };
            if method == "DELETE" {
                j.cancel.store(true, Ordering::Relaxed);
                if j.status == "scraping" {
                    j.status = "cancelled";
                }
                return (200, json!({ "success": true, "status": "cancelled" }));
            }
            if parts.last() == Some(&"errors") {
                return (200, json!({ "errors": j.errors.iter().map(|e| json!({ "id": mcp::random_hex()[..8], "url": e["url"], "error": e["error"], "timestamp": iso(j.created) })).collect::<Vec<_>>(), "robotsBlocked": j.robots }));
            }
            let mut v = json!({ "success": true, "status": j.status, "completed": j.data.len(), "total": j.total.max(j.data.len()), "creditsUsed": j.data.len(),
                "expiresAt": iso(j.created + 3600), "next": null, "data": j.data });
            if !j.error.is_empty() {
                v["error"] = json!(j.error);
            }
            let _ = j.kind;
            (200, v)
        }
        ("POST", ["v2", "map"]) => {
            let Some(url) = a["url"].as_str().filter(|u| u.starts_with("http")) else { return fail(400, "url is required (an http(s) address)") };
            if let Some(why) = refused(url) {
                return fail(403, why);
            }
            match mcp::call_tool("map_site", json!({ "url": url, "under": "/", "search": a["search"], "limit": a["limit"].as_u64().unwrap_or(1000).min(1000) }), proxy) {
                Ok(m) => (200, json!({ "success": true, "links": m["urls"] })),
                Err(e) => fail(500, e),
            }
        }
        ("POST", ["v2", "search"]) => {
            let Some(q) = a["query"].as_str().filter(|q| !q.trim().is_empty()) else { return fail(400, "query is required") };
            let limit = a["limit"].as_u64().unwrap_or(5).clamp(1, 30);
            let read = if a["scrapeOptions"]["formats"].as_array().is_some_and(|f| !f.is_empty()) { limit.min(5) } else { 0 };
            match mcp::web_search(proxy, &json!({ "query": q, "limit": limit, "read": read, "max_chars": 40_000 })) {
                Ok(r) => (200, json!({ "success": true, "data": { "web": r["results"].as_array().into_iter().flatten().map(|x| {
                    let mut w = json!({ "url": x["url"], "title": x["title"], "description": x["snippet"] });
                    if x["content"].is_string() {
                        w["markdown"] = x["content"].clone();
                    }
                    w
                }).collect::<Vec<_>>() } })),
                Err(e) => fail(500, e),
            }
        }
        _ => fail(404, format!("Valerie doesn't answer {method} {path}: it serves scrape, crawl, batch scrape, map and search (the Firecrawl v2 API)")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_slow_page_holds_up_only_its_own_tab() {
        // The slow page ends once the six others have. In threes, the last four would wait for it.
        let read = std::sync::atomic::AtomicUsize::new(0);
        let got = each(&[true, false, false, false, false, false, false], 3, |slow| {
            if !*slow {
                read.fetch_add(1, Ordering::Relaxed);
                return Ok(json!("read"));
            }
            let began = Instant::now();
            while read.load(Ordering::Relaxed) < 6 {
                if began.elapsed().as_secs() > 20 {
                    return Ok(json!("the others waited for it"));
                }
                std::thread::sleep(std::time::Duration::from_millis(5));
            }
            Err("slow".into())
        });
        assert_eq!(got.len(), 7);
        assert_eq!(got[0], Err("slow".to_string()));
        assert!(got[1..].iter().all(|r| r == &Ok(json!("read"))));
        assert!(each(&[] as &[u64], 3, |_| Ok(json!(1))).is_empty());
    }

    #[test]
    fn robots_rules_pick_the_longest_match() {
        let rules = robots_rules("User-agent: Googlebot\nDisallow: /\n\nUser-agent: *\nDisallow: /private\nAllow: /private/ok\nDisallow: /*.pdf$\n");
        assert!(robots_allow(&rules, "/docs/a"));
        assert!(!robots_allow(&rules, "/private/x"));
        assert!(robots_allow(&rules, "/private/ok/y"));
        assert!(!robots_allow(&rules, "/files/a.pdf"));
        assert!(robots_allow(&rules, "/files/a.pdf?x=1"));
        assert!(robots_allow(&robots_rules(""), "/anything"));
        // A group naming Valerie wins over the one for every robot.
        assert!(robots_allow(&robots_rules("User-agent: *\nDisallow: /\nUser-agent: Valerie\nAllow: /\n"), "/x"));
    }

    #[test]
    fn saved_pages_get_safe_unique_names() {
        let mut taken = HashSet::new();
        assert_eq!(file_name("https://docs.x.com/3/library/os.html", "docs.x.com", &mut taken), "3-library-os.md");
        assert_eq!(file_name("https://docs.x.com/", "docs.x.com", &mut taken), "index.md");
        assert_eq!(file_name("https://docs.x.com/3/library/os.htm", "docs.x.com", &mut taken), "3-library-os-2.md");
        assert_eq!(file_name("https://blog.x.com/a?b=1", "docs.x.com", &mut taken), "blog.x.com-a-b-1.md");
    }

    #[test]
    fn firecrawl_documents_have_the_formats_asked_for() {
        let p = json!({ "url": "https://x.com/a", "requested": "https://x.com/a/", "title": "A", "content": "# A", "status": 200, "links": [{ "text": "b", "url": "https://x.com/b" }] });
        let d = document(&p, &json!({}));
        assert_eq!((d["markdown"].as_str(), d["metadata"]["sourceURL"].as_str(), d.get("links")), (Some("# A"), Some("https://x.com/a/"), None));
        let d = document(&p, &json!({ "formats": ["links", { "type": "summary" }] }));
        assert!(d.get("markdown").is_none() && d["links"][0] == "https://x.com/b" && d["warning"].as_str().unwrap().contains("summary"));
    }
}
