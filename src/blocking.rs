//! Content blocking: downloads the filter lists, turns them into WebKit's content rules, and adds to pages what those
//! rules can't say (scriptlets, hiding by text, YouTube's ads). `filters.rs` reads the lists.
//!
//! An engine that asks about each request uses `decide` for requests and `page_script(url, true)` for what goes into a page.
#[cfg_attr(not(test), allow(unused_imports))]
pub use crate::filters::parse_hosts;
use crate::filters::{site_matches, webkit_can_hide, Decision, Engine, Extra, Filters, Kind, Net, PageFilters, Pages, Pattern, Request, Sites, USUAL_KINDS};
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::sync::{Arc, RwLock};

/// WebKit rejects rule lists above 150k rules.
const MAX_RULES: usize = 145_000;

/// Hide the most common ad containers that domain blocking leaves as empty boxes.
const COSMETIC: &str = ".adsbygoogle, ins.adsbygoogle, [id^='google_ads_iframe'], [id^='div-gpt-ad'], .ad-slot, .ad-banner, \
    [data-ad-slot], [data-google-query-id], amp-ad, .taboola, [id^='taboola-'], .OUTBRAIN, [data-widget-id^='outbrain']";

pub fn dir() -> PathBuf {
    crate::config::data_dir().join("blocklists")
}

fn regex_escape(d: &str) -> String {
    d.replace('.', "\\.")
}

/// Valerie's own exceptions: what lists block but sign-in and checkout pages need (content_blocking.allow_fraud_checks).
const FRAUD_CHECKS: &str = include_str!("../config/fraud-checks.txt");
/// Written into the cached results, so a Valerie that turns filters into rules differently builds them again.
const BUILD: &str = "3";
/// Block rules per compiled list. WebKit takes 150,000 rules, and compiling gets slower faster than lists get longer.
const PER_LIST: usize = 60_000;

/// One WebKit rule's trigger, put together from a filter's parts.
struct Trigger<'a> {
    address: &'a str,
    case: bool,
    party: Option<bool>,
    kinds: Option<Vec<&'static str>>,
    /// The page's sites: (names, whether the rule is for them or for all others).
    sites: Option<(&'a [String], bool)>,
    /// Instead of `sites`: the page's address fits this.
    page: Option<&'a str>,
}

impl Trigger<'_> {
    fn any(address: &str) -> Trigger<'_> {
        Trigger { address, case: false, party: None, kinds: None, sites: None, page: None }
    }

    fn rule(&self, action: &str) -> String {
        let quote = |s: &str| Value::String(s.to_string()).to_string();
        let list = |l: Vec<String>| l.join(",");
        let mut t = format!("{{\"trigger\":{{\"url-filter\":{}", quote(self.address));
        if self.case {
            t.push_str(",\"url-filter-is-case-sensitive\":true");
        }
        if let Some(third) = self.party {
            t.push_str(if third { ",\"load-type\":[\"third-party\"]" } else { ",\"load-type\":[\"first-party\"]" });
        }
        if let Some(k) = &self.kinds {
            t.push_str(&format!(",\"resource-type\":[{}]", list(k.iter().map(|k| quote(k)).collect())));
        }
        if let Some((sites, only)) = self.sites {
            // Names with any ending ("google.*") have to be written as page addresses, and then all of them do.
            if sites.iter().any(|s| s.ends_with(".*")) {
                let l = sites.iter().map(|s| quote(&site_address(s))).collect();
                t.push_str(&format!(",\"{}\":[{}]", if only { "if-top-url" } else { "unless-top-url" }, list(l)));
            } else {
                let l = sites.iter().map(|s| quote(&format!("*{s}"))).collect();
                t.push_str(&format!(",\"{}\":[{}]", if only { "if-domain" } else { "unless-domain" }, list(l)));
            }
        } else if let Some(p) = self.page {
            t.push_str(&format!(",\"if-top-url\":[{}]", quote(p)));
        }
        t.push_str(&format!("}},\"action\":{action}}}"));
        t
    }
}

const BLOCK: &str = "{\"type\":\"block\"}";
const IGNORE: &str = "{\"type\":\"ignore-previous-rules\"}";

fn hide(selector: &str) -> String {
    format!("{{\"type\":\"css-display-none\",\"selector\":{}}}", Value::String(selector.to_string()))
}

fn host_address(host: &str) -> String {
    format!("^[^:]+://+([^:/]+\\.)?{}[:/]", regex_escape(host))
}

/// A site as an address its pages fit: "google.*" takes one or two short labels after the name.
fn site_address(site: &str) -> String {
    match site.strip_suffix(".*") {
        Some(name) => format!("^[^:]+://+([^:/]+\\.)?{}\\.[a-z]+(\\.[a-z][a-z])?[:/]", regex_escape(name)),
        None => host_address(site),
    }
}

/// WebKit's names for kinds of requests; None when the filter names none (it then takes all, pages included).
fn webkit_kinds(bits: u16) -> Option<Vec<&'static str>> {
    if bits & USUAL_KINDS == USUAL_KINDS {
        return None;
    }
    let names: [(Kind, &[&str]); 11] = [
        (Kind::Script, &["script"]),
        (Kind::Image, &["image"]),
        (Kind::Style, &["style-sheet"]),
        (Kind::Font, &["font"]),
        (Kind::Media, &["media"]),
        (Kind::Xhr, &["fetch"]),
        (Kind::Frame, &["document"]),
        (Kind::WebSocket, &["websocket"]),
        (Kind::Ping, &["ping"]),
        (Kind::Object, &["other"]),
        (Kind::Other, &["other"]),
    ];
    let mut out: Vec<&str> = names.iter().filter(|(k, _)| bits & k.bit() != 0).flat_map(|(_, n)| n.iter().copied()).collect();
    if bits & Kind::Document.bit() != 0 && !out.contains(&"document") {
        out.push("document");
    }
    out.dedup();
    Some(out)
}

/// The rules of one filter. `apart`: rules that need exceptions of their own right after them.
fn net_rules(n: &Net, out: &mut Vec<String>, apart: &mut Vec<String>) {
    let addresses: Vec<String> = match &n.pattern {
        _ if n.any_address() && !n.to.yes.is_empty() => n.to.yes.iter().map(|d| site_address(d)).collect(),
        // Both an address and places it may go to: WebKit has no "and".
        _ if !n.to.yes.is_empty() => return,
        Pattern::Host(h) => vec![host_address(h)],
        Pattern::Text(t) => vec![filter_regex(t)],
        Pattern::Regex(r) => match r.for_webkit() {
            Some(l) => l,
            None => return,
        },
    };
    let kinds = webkit_kinds(n.kinds);
    if kinds.as_ref().is_some_and(Vec::is_empty) {
        return; // Pop-ups only, which Valerie's own pop-up blocker deals with.
    }
    let action = if n.exception { IGNORE } else { BLOCK };
    let sites = match (&n.sites.yes[..], &n.sites.no[..]) {
        ([], []) => None,
        ([], no) => Some((no, false)),
        (yes, _) => Some((yes, true)),
    };
    let both = !n.sites.yes.is_empty() && !n.sites.no.is_empty();
    let into = if !n.exception && (both || !n.to.no.is_empty()) { &mut *apart } else { out };
    for a in &addresses {
        let t = Trigger { address: a, case: n.match_case, party: n.third_party, kinds: kinds.clone(), sites, page: None };
        into.push(t.rule(action));
        if both && !n.exception {
            into.push(Trigger { sites: Some((&n.sites.no, true)), kinds: kinds.clone(), ..Trigger { address: a, case: n.match_case, party: n.third_party, kinds: None, sites: None, page: None } }.rule(IGNORE));
        }
    }
    if !n.exception {
        for d in &n.to.no {
            // "~com" leaves out a whole ending.
            into.push(Trigger { sites, kinds: kinds.clone(), ..Trigger::any(&site_address(d)) }.rule(IGNORE));
        }
    }
}

/// Everything the lists say about requests and plain hiding, as JSON for WebKit rule lists. Each has its own exceptions,
/// because WebKit applies them only within one list.
pub fn webkit_rules(f: &Filters) -> Vec<String> {
    let (mut blocks, mut apart, mut exceptions, mut important, mut pages) = (Vec::new(), Vec::new(), Vec::new(), Vec::new(), Vec::new());
    // Exceptions that nothing outweighs: single requests and whole pages.
    let (mut last, mut whole_pages) = (Vec::new(), Vec::new());
    blocks.extend(f.hosts.iter().map(|h| Trigger::any(&host_address(h)).rule(BLOCK)));
    for n in f.nets.iter().filter(|n| !n.redirect_only) {
        let page = n.kinds & Kind::Document.bit() != 0;
        if n.exception && page {
            // "@@||site^$document": nothing on the site's pages is blocked or hidden.
            let address = match &n.pattern {
                Pattern::Host(h) => host_address(h),
                Pattern::Text(t) => filter_regex(t),
                Pattern::Regex(_) => continue,
            };
            whole_pages.push(Trigger { page: Some(&address), ..Trigger::any(".*") }.rule(IGNORE));
        } else {
            let into = if n.exception && n.important { &mut last } else if n.exception { &mut exceptions } else if page { &mut pages } else if n.important { &mut important } else { &mut blocks };
            net_rules(n, into, &mut apart);
        }
    }
    // A page that you open yourself is never blocked by a filter for ads, only by one that means pages ($document).
    let own_pages = "{\"trigger\":{\"url-filter\":\".*\",\"resource-type\":[\"document\"],\"load-context\":[\"top-frame\"]},\"action\":{\"type\":\"ignore-previous-rules\"}}".to_string();
    let mut lists = Vec::new();
    let after = exceptions.len() + important.len() + last.len() + pages.len() + whole_pages.len() + 1;
    apart.extend(blocks);
    if apart.is_empty() {
        apart.push(own_pages.clone());
    }
    for (i, part) in apart.chunks(PER_LIST.min(MAX_RULES.saturating_sub(after)).max(1)).enumerate() {
        let (first, none) = (i == 0, Vec::new());
        let all: Vec<&str> = [part, &exceptions, if first { &important } else { &none }, &last, std::slice::from_ref(&own_pages), if first { &pages } else { &none }, &whole_pages]
            .into_iter()
            .flatten()
            .map(String::as_str)
            .collect();
        lists.push(format!("[{}]", all.join(",")));
    }
    if f.cosmetics.iter().any(|c| matches!(c.extra, Extra::Hide(_))) {
        lists.push(hiding_rules(f, &whole_pages));
    }
    lists
}

/// The element and attribute of a selector like `a[href^="https://ads.example/"]`, and whether it's the start of a web address.
fn one_attribute(s: &str) -> Option<(&str, &str, bool)> {
    let (tag, rest) = s.strip_suffix(']')?.split_once('[')?;
    let name = rest.find(|c: char| !(c.is_ascii_alphanumeric() || c == '-' || c == '_')).unwrap_or(rest.len());
    let (attribute, test) = rest.split_at(name);
    let value = test.trim_start_matches(['^', '$', '*', '~', '|']).strip_prefix('=');
    let quoted = |v: &str| v.len() > 1 && v.starts_with(['"', '\'']) && v[1..].find(&v[..1]) == Some(v.len() - 2) && !v.contains('\\');
    if attribute.is_empty() || !tag.chars().all(|c| c.is_ascii_alphanumeric() || c == '-') || !(test.is_empty() || value.is_some_and(quoted)) {
        return None;
    }
    Some((tag, attribute, attribute == "href" && test.starts_with("^=") && test[3..].starts_with("http")))
}

/// Selectors that look at one attribute, put together per attribute: WebKit tries each selector without a class or id on
/// every element, and lists have hundreds of them for links to ad sites.
fn grouped(selectors: &[&str]) -> Vec<String> {
    let (mut out, mut groups) = (Vec::new(), std::collections::BTreeMap::<_, Vec<&str>>::new());
    for s in selectors {
        match one_attribute(s) {
            Some(k) => groups.entry(k).or_default().push(&s[k.0.len()..]),
            None => out.push(s.to_string()),
        }
    }
    for ((tag, attribute, web), tests) in groups {
        match &tests[..] {
            [one] => out.push(format!("{tag}{one}")),
            all => out.push(format!("{tag}[{attribute}{}]:is({})", if web { "^=\"http\"" } else { "" }, all.join(","))),
        }
    }
    out
}

/// Plain hiding rules, in one list of their own.
fn hiding_rules(f: &Filters, whole_pages: &[String]) -> String {
    let exceptions = crate::filters::sites_excepted(f);
    let nowhere: std::collections::HashSet<&Extra> = f.cosmetics.iter().filter(|c| c.exception && c.sites.everywhere()).map(|c| &c.extra).collect();
    let mut out: Vec<String> = Vec::new();
    // Only pages have something to hide: asking about their scripts and pictures too would slow each page down.
    let any = |sites| Trigger { sites, kinds: Some(vec!["document"]), ..Trigger::any(".*") };
    // Generic selectors go in batches; those that some sites are spared from go with those sites' names.
    let (mut generic, mut spared) = (Vec::<&str>::new(), std::collections::BTreeMap::<Vec<String>, Vec<&str>>::new());
    let mut by_site = std::collections::BTreeMap::<&Sites, Vec<&str>>::new();
    let mut seen = std::collections::HashSet::new();
    for c in f.cosmetics.iter().filter(|c| !c.exception && !nowhere.contains(&c.extra)) {
        let Extra::Hide(s) = &c.extra else { continue };
        if c.sites.yes.is_empty() {
            if !seen.insert(s) && c.sites.no.is_empty() {
                continue;
            }
            let mut not: Vec<String> = c.sites.no.clone();
            not.extend(exceptions.get(&c.extra).into_iter().flatten().map(|s| s.to_string()));
            not.sort_unstable();
            not.dedup();
            if not.is_empty() { generic.push(s) } else { spared.entry(not).or_default().push(s) }
        } else if webkit_can_hide(c, &exceptions) {
            by_site.entry(&c.sites).or_default().push(s);
        }
    }
    for part in grouped(&generic).chunks(500) {
        out.push(any(None).rule(&hide(&part.join(","))));
    }
    for (not, selectors) in &spared {
        out.push(any(Some((not, false))).rule(&hide(&selectors.join(","))));
    }
    let off = |out: &mut Vec<String>, both: bool| {
        for n in f.no_hide.iter().filter(|n| if both { n.generic && n.specific } else { n.generic && !n.specific }) {
            // These look at the page's own address, so "$domain=" says the same thing another way.
            let addresses: Vec<String> = match &n.net.pattern {
                _ if n.net.any_address() => n.net.sites.yes.iter().map(|s| site_address(s)).collect(),
                Pattern::Host(h) => vec![host_address(h)],
                Pattern::Text(t) => vec![filter_regex(t)],
                Pattern::Regex(r) => r.for_webkit().unwrap_or_default(),
            };
            out.extend(addresses.iter().map(|a| Trigger { kinds: Some(vec!["document"]), ..Trigger::any(a) }.rule(IGNORE)));
        }
    };
    off(&mut out, false);
    for (sites, selectors) in &by_site {
        for part in selectors.chunks(100) {
            out.push(any(Some((&sites.yes, true))).rule(&hide(&part.join(","))));
        }
    }
    off(&mut out, true);
    out.extend(whole_pages.iter().cloned());
    out.truncate(MAX_RULES);
    format!("[{}]", out.join(","))
}

/// An Adblock address pattern as a WebKit url-filter: ||host anchors to a domain, | to the start or end, * is anything,
/// ^ is a separator.
fn filter_regex(pattern: &str) -> String {
    let mut p = pattern;
    let mut out = String::new();
    let host_anchor = p.starts_with("||");
    if host_anchor {
        p = &p[2..];
        out.push_str("^[^:]+://+([^:/]+\\.)?");
    } else if let Some(rest) = p.strip_prefix('|') {
        p = rest;
        out.push('^');
    }
    let end_anchor = p.ends_with('|') && !p.ends_with("\\|");
    if end_anchor {
        p = &p[..p.len() - 1];
    }
    // Stars at either end say nothing.
    let p = if out.is_empty() { p.trim_start_matches('*') } else { p };
    let p = if end_anchor { p } else { p.trim_end_matches('*') };
    if p.is_empty() && !host_anchor {
        return ".*".into();
    }
    let mut in_host = host_anchor;
    let chars: Vec<char> = p.chars().collect();
    for (i, c) in chars.iter().enumerate() {
        match c {
            '*' => out.push_str(".*"),
            '^' if i + 1 == chars.len() => {
                // A trailing separator after a host is the port or the path; elsewhere it may also be the end.
                if in_host {
                    out.push_str("[:/]");
                }
            }
            '^' => out.push_str("[^a-zA-Z0-9_.%-]"),
            '.' | '+' | '?' | '(' | ')' | '{' | '}' | '[' | ']' | '\\' | '$' | '|' => {
                out.push('\\');
                out.push(*c);
            }
            c => out.push(*c),
        }
        if matches!(c, '/' | '^' | ':' | '?' | '*') {
            in_host = false;
        }
    }
    if end_anchor {
        out.push('$');
    }
    out
}

/// Your own `rules:` entries that block requests, as Adblock filters (Adblock syntax, or an address with * wildcards).
pub fn user_rules(rules: &[crate::config::NetRule]) -> String {
    let mut text = String::from("[Adblock Plus 2.0]\n");
    for r in rules.iter().filter(|r| !r.block.trim().is_empty()) {
        let b = r.block.trim();
        let line = if b.contains("://") && !b.starts_with(['|', '/']) && !b.starts_with("@@") { format!("|{b}") } else { b.to_string() };
        let site = r.site.trim();
        let opts = if site.is_empty() { String::new() } else { format!("{}domain={site}", if line.contains('$') { "," } else { "$" }) };
        text.push_str(&format!("{line}{opts}\n"));
    }
    text
}

/// Whether Valerie can use a `rules:` entry's `block`.
pub fn usable_rule(rule: &crate::config::NetRule) -> bool {
    let mut f = Filters::default();
    f.add(&user_rules(std::slice::from_ref(rule)));
    let (mut a, mut b) = (Vec::new(), Vec::new());
    f.nets.iter().for_each(|n| net_rules(n, &mut a, &mut b));
    !(f.hosts.is_empty() && f.cosmetics.is_empty() && a.is_empty() && b.is_empty())
}

/// WebKit content-rule JSON for a hosts list alone: what the iPhone app's bundled list is made of.
#[cfg_attr(not(test), allow(dead_code))]
pub fn rules_json(domains: &[String], allow: &[String]) -> String {
    let mut seen = std::collections::HashSet::new();
    let mut rules: Vec<Value> = domains
        .iter()
        .filter(|d| seen.insert(d.as_str()))
        .take(MAX_RULES - 2)
        .map(|d| json!({ "trigger": { "url-filter": host_address(d) }, "action": { "type": "block" } }))
        .collect();
    rules.push(json!({ "trigger": { "url-filter": ".*" }, "action": { "type": "css-display-none", "selector": COSMETIC } }));
    if !allow.is_empty() {
        let domains: Vec<String> = allow.iter().map(|a| format!("*{}", a.trim_start_matches("*."))).collect();
        rules.push(json!({ "trigger": { "url-filter": ".*", "if-domain": domains }, "action": { "type": "ignore-previous-rules" } }));
    }
    Value::Array(rules).to_string()
}

fn cache_path(url: &str) -> PathBuf {
    let h = url.bytes().fold(0xcbf29ce484222325u64, |h, b| (h ^ b as u64).wrapping_mul(0x100000001b3));
    dir().join(format!("{h:016x}.txt"))
}

fn fresh(path: &Path, max_age_days: f64) -> bool {
    std::fs::metadata(path)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.elapsed().ok())
        .is_some_and(|age| age.as_secs_f64() < max_age_days * 86400.0)
}

/// Downloads the lists that are older than `refresh_days`. An old copy does when a download fails.
fn download(urls: &[String], refresh_days: f64) -> Result<()> {
    std::fs::create_dir_all(dir())?;
    let mut missing = Vec::new();
    for url in urls {
        let path = cache_path(url);
        if fresh(&path, refresh_days) {
            continue;
        }
        let tmp = path.with_extension("download");
        let ok = crate::platform::command("curl").args(["-fsSL", "--max-time", "60", "-o"]).arg(&tmp).arg(url).status().is_ok_and(|s| s.success());
        if ok {
            std::fs::rename(&tmp, &path)?;
        } else {
            crate::log::line("blocking", format!("couldn't download {url}; {}", if path.exists() { "using the copy from last time" } else { "going on without it" }));
            if !path.exists() {
                missing.push(url.as_str());
            }
        }
    }
    if !urls.is_empty() && missing.len() == urls.len() {
        bail!("none of the lists could be downloaded");
    }
    Ok(())
}

pub fn hash(s: &str) -> String {
    hash_bytes(s.as_bytes())
}

fn hash_bytes(b: &[u8]) -> String {
    format!("{:016x}", b.iter().fold(0xcbf29ce484222325u64, |h, b| (h ^ *b as u64).wrapping_mul(0x100000001b3)))
}

/// What the settings say about blocking, as far as the lists depend on it.
#[derive(Clone, Default, PartialEq, Debug)]
pub struct Settings {
    pub lists: Vec<String>,
    pub refresh_days: f64,
    pub allow_fraud_checks: bool,
    /// Your own `rules:`, in Adblock syntax.
    pub mine: String,
}

impl Settings {
    fn key(&self) -> String {
        hash(&format!("{BUILD}\n{}\n{}\n{}\n{}", self.lists.join("\n"), self.allow_fraud_checks, FRAUD_CHECKS, self.mine))
    }

    /// The settings and the lists as they are on disk now.
    fn input(&self) -> String {
        let files: Vec<String> = self.lists.iter().map(|u| std::fs::read(cache_path(u)).map(|b| hash_bytes(&b)).unwrap_or_default()).collect();
        hash(&format!("{}\n{}", self.key(), files.join("\n")))
    }

    fn fresh(&self) -> bool {
        self.lists.iter().all(|u| fresh(&cache_path(u), self.refresh_days))
    }

    /// The lists' filters and your own ones apart: yours hold even where a list makes an exception.
    fn read(&self) -> (Filters, Filters) {
        let (mut all, mut mine) = (Filters::default(), Filters::default());
        for url in &self.lists {
            if let Ok(b) = std::fs::read(cache_path(url)) {
                all.add(&String::from_utf8_lossy(&b));
            }
        }
        if !self.lists.is_empty() {
            all.add(&format!("[Adblock]\n##{COSMETIC}\n"));
        }
        if self.allow_fraud_checks {
            all.add(FRAUD_CHECKS);
        }
        mine.add(&self.mine);
        // Nothing in a list outweighs what you let through.
        all.nets.extend(mine.nets.iter().filter(|n| n.exception).map(|n| Net { important: true, ..n.clone() }));
        all.cosmetics.append(&mut mine.cosmetics);
        all.finish();
        mine.finish();
        (all, mine)
    }
}

/// What was compiled last: which settings and files it's from, and the names WebKit keeps the lists under.
#[derive(Serialize, Deserialize, Default, Clone, Debug)]
pub struct Compiled {
    key: String,
    input: String,
    pub ids: Vec<String>,
}

/// Lists ready to be compiled, or already compiled (no JSON).
pub struct Built {
    lists: Vec<(String, Option<String>)>,
    pages: Pages,
    pub compiled: Compiled,
}

fn compiled_path() -> PathBuf {
    dir().join("compiled.json")
}

fn pages_path() -> PathBuf {
    dir().join("pages.json")
}

/// What the last launch compiled, when the settings are still the same. The lists may since have aged: see `refresh`.
pub fn ready(s: &Settings) -> Option<Built> {
    let compiled: Compiled = serde_json::from_slice(&std::fs::read(compiled_path()).ok()?).ok().filter(|c: &Compiled| c.key == s.key())?;
    let pages = serde_json::from_slice(&std::fs::read(pages_path()).ok()?).ok()?;
    Some(Built { lists: compiled.ids.iter().map(|i| (i.clone(), None)).collect(), pages, compiled })
}

/// The rule lists that the last launch compiled for these settings.
fn last_ids() -> Option<Vec<String>> {
    let c: Compiled = serde_json::from_slice(&std::fs::read(compiled_path()).ok()?).ok()?;
    settings().filter(|s| c.key == s.key()).map(|_| c.ids)
}

/// Reads the last launch's page filters ahead of its rules. Quick, but not for the main thread.
pub fn load_pages() {
    let Some(b) = settings().and_then(|s| ready(&s)) else { return };
    if let Some(n) = NOW.write().ok().as_deref_mut().and_then(Option::as_mut) {
        n.pages = Arc::new(b.pages);
    }
}

/// Downloads lists that are due and builds rules if anything changed since `before`. `careful`: leave out what WebKit
/// might refuse, after it refused the rest.
pub fn refresh(s: &Settings, before: Option<&Compiled>, careful: bool) -> Result<Option<Built>> {
    if !s.fresh() {
        download(&s.lists, s.refresh_days)?;
    } else if before.is_some() && !careful {
        return Ok(None);
    }
    let compiled = Compiled { key: s.key(), input: s.input(), ids: vec![] };
    if !careful && before.is_some_and(|b| b.input == compiled.input) {
        return Ok(None);
    }
    let start = std::time::Instant::now();
    let (mut all, mut mine) = s.read();
    if careful {
        all.nets.retain(|n| matches!(n.pattern, Pattern::Host(_)) && n.sites.everywhere());
        mine = Filters::default();
    }
    let mut lists = webkit_rules(&all);
    if !mine.hosts.is_empty() || !mine.nets.is_empty() {
        lists.insert(0, webkit_rules(&mine).remove(0));
    }
    let pages = Pages::new(&all, false);
    crate::log::line("blocking", format!("read {} hosts, {} request filters and {} page filters in {} ms", all.hosts.len(), all.nets.len(), all.cosmetics.len(), start.elapsed().as_millis()));
    let lists: Vec<(String, Option<String>)> = lists.into_iter().map(|j| (format!("valerie-{}", hash(&j)), Some(j))).collect();
    let compiled = Compiled { ids: lists.iter().map(|l| l.0.clone()).collect(), ..compiled };
    Ok(Some(Built { lists, pages, compiled }))
}

/// Blocking as it is right now, for pages about to open.
#[derive(Default)]
struct Now {
    on: bool,
    /// Sites where it's off.
    allow: Vec<String>,
    youtube: bool,
    settings: Settings,
    pages: Arc<Pages>,
    /// For engines that ask about each request; made when the first one does.
    engine: Option<Arc<Engine>>,
}

static NOW: RwLock<Option<Now>> = RwLock::new(None);

fn now<R>(f: impl FnOnce(&Now) -> R) -> Option<R> {
    NOW.read().ok().and_then(|n| n.as_ref().map(f))
}

/// Takes over the settings. True when the lists have to be looked at again; the rest already holds for the next page.
pub fn set(on: bool, allow: Vec<String>, youtube: bool, settings: Settings) -> bool {
    let Ok(mut n) = NOW.write() else { return false };
    let n = n.get_or_insert_with(Now::default);
    let again = n.settings != settings || n.on != on;
    if again {
        n.engine = None;
    }
    (n.on, n.allow, n.youtube, n.settings) = (on, allow, youtube, settings);
    again
}

/// Remembers what was built, once WebKit has compiled it.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
fn keep(compiled: &Compiled, pages: &Pages) {
    let write = || -> Result<()> {
        std::fs::create_dir_all(dir())?;
        std::fs::write(pages_path(), serde_json::to_vec(pages)?)?;
        std::fs::write(compiled_path(), serde_json::to_vec(compiled)?)?;
        Ok(())
    };
    if let Err(e) = write() {
        crate::log::line("blocking", format!("couldn't save the compiled lists' names: {e:#}"));
    }
}

/// The settings in use, or None when blocking is off.
pub fn settings() -> Option<Settings> {
    now(|n| n.on.then(|| n.settings.clone())).flatten()
}

/// Whether blocking is on for a page.
pub fn on_for(url: &str) -> bool {
    let host = crate::filters::host_of(url).to_ascii_lowercase();
    now(|n| n.on && !n.allow.iter().any(|a| site_matches(a.trim_start_matches("*."), &host))).unwrap_or(false)
}

/// What to do with a request, for engines that ask (WebKit has the same filters as rules). Safe on any thread. The first
/// call reads the lists, which takes a moment: make it early, off the main thread.
#[allow(dead_code)]
pub fn decide(r: &Request) -> Decision {
    if !on_for(r.page) {
        return Decision::Allow;
    }
    engine().map_or(Decision::Allow, |e| e.decide(r))
}

#[allow(dead_code)]
fn engine() -> Option<Arc<Engine>> {
    if let Some(e) = now(|n| n.engine.clone()).flatten() {
        return Some(e);
    }
    // One thread reads the lists; others that ask meanwhile wait for it, and nobody else does.
    static READING: std::sync::Mutex<()> = std::sync::Mutex::new(());
    let _reading = READING.lock().ok()?;
    let (made, settings) = now(|n| (n.engine.clone(), n.settings.clone()))?;
    if made.is_some() {
        return made;
    }
    let (mut all, mut mine) = settings.read();
    mine.nets.iter_mut().for_each(|n| n.important = !n.exception);
    all.nets.append(&mut mine.nets);
    all.hosts.append(&mut mine.hosts);
    let engine = Some(Arc::new(Engine::new(all)));
    NOW.write().ok()?.as_mut()?.engine.clone_from(&engine);
    engine
}

const YOUTUBE: &[&str] = &["youtube.com", "youtube-nocookie.com", "youtubekids.com"];

/// The script to run in a page (or iframe) at `url` before the page's own, in the page's world, or None when nothing is
/// needed there. It checks the site itself, so it may stay while other sites open. `everything`: also plain hiding rules,
/// for an engine that has no rules of its own. Whether blocking is on for the tab is the caller's to ask (`on_for`).
pub fn page_script(url: &str, everything: bool) -> Option<String> {
    let host = crate::filters::host_of(url).to_ascii_lowercase();
    if host.is_empty() || !url.starts_with("http") {
        return None;
    }
    let youtube = YOUTUBE.iter().any(|y| site_matches(y, &host));
    let ours = youtube && now(|n| n.youtube).unwrap_or(false);
    let pages = if everything { engine().map(|e| e.pages.page(url)) } else { now(|n| n.pages.clone()).map(|p| p.page(url)) };
    let mut p: PageFilters = pages.unwrap_or_default();
    if youtube {
        // Two sets of hands in YouTube's player would trip over each other: ours or nobody's.
        p.scripts.clear();
    }
    if p.is_empty() && !ours {
        return None;
    }
    let mut js = format!("(() => {{ if (location.hostname !== {}) return;\n", json!(host));
    if ours {
        js.push_str(&crate::app::ui("youtube-ads.js"));
    }
    if !p.is_empty() {
        js.push_str(&format!("const PLAN = {};\n{}", json!({ "css": p.css, "steps": p.steps, "scripts": p.scripts }), crate::app::ui("filters.js")));
    }
    js.push_str("\n})();");
    Some(js)
}

#[cfg(target_os = "macos")]
pub mod mac {
    use super::{Built, Compiled};
    use objc2::rc::{Retained, Weak};
    use objc2::runtime::AnyObject;
    use objc2::{class, msg_send, sel};
    use objc2_foundation::NSString;
    use std::cell::RefCell;
    use std::collections::{HashMap, HashSet, VecDeque};
    use wry::{WebView, WebViewExtMacOS};

    type Done = Box<dyn FnOnce(Result<Vec<Retained<AnyObject>>, String>)>;

    /// What a page's own controller has been given.
    struct Given {
        controller: Weak<AnyObject>,
        lists: bool,
        /// Scripts by the site they're for.
        scripts: HashMap<String, Option<Retained<AnyObject>>>,
    }

    /// What was blocked on a page.
    #[derive(Default, Clone)]
    pub struct Blocked {
        pub count: u32,
        /// The latest addresses, newest last.
        pub latest: VecDeque<String>,
        /// All of them, so one that the page asks for again counts once.
        seen: HashSet<u64>,
    }

    thread_local! {
        static LISTS: RefCell<Vec<Retained<AnyObject>>> = const { RefCell::new(Vec::new()) };
        static GIVEN: RefCell<HashMap<usize, Given>> = RefCell::new(HashMap::new());
        static BLOCKED: RefCell<HashMap<usize, Blocked>> = RefCell::new(HashMap::new());
    }

    /// WebKit's compiled lists, in Valerie's own data folder: the usual place is shared by every copy of the app.
    fn store() -> Retained<AnyObject> {
        thread_local!(static STORE: std::cell::OnceCell<Retained<AnyObject>> = const { std::cell::OnceCell::new() });
        STORE.with(|s| s.get_or_init(|| unsafe {
            let dir = super::dir().join("compiled");
            let _ = std::fs::create_dir_all(&dir);
            let url = objc2_foundation::NSURL::fileURLWithPath(&NSString::from_str(&dir.to_string_lossy()));
            let own: Option<Retained<AnyObject>> = msg_send![class!(WKContentRuleListStore), storeWithURL: &*url];
            own.unwrap_or_else(|| msg_send![class!(WKContentRuleListStore), defaultStore])
        }).clone())
    }

    fn handler(done: impl FnOnce(Result<Retained<AnyObject>, String>) + 'static) -> block2::RcBlock<dyn Fn(*mut AnyObject, *mut AnyObject)> {
        let done = std::cell::Cell::new(Some(done));
        block2::RcBlock::new(move |list: *mut AnyObject, error: *mut AnyObject| {
            let Some(done) = done.take() else { return };
            done(match unsafe { Retained::retain(list) } {
                Some(l) => Ok(l),
                None if error.is_null() => Err("no rule list".into()),
                None => Err(unsafe {
                    let d: Retained<NSString> = msg_send![error, localizedDescription];
                    d.to_string()
                }),
            })
        })
    }

    /// Looks up or compiles each list in turn (WebKit works on them off the main thread), then hands over all of them.
    fn compile(mut lists: VecDeque<(String, Option<String>)>, mut have: Vec<Retained<AnyObject>>, done: Done) {
        let Some((id, json)) = lists.pop_front() else { return done(Ok(have)) };
        let name = NSString::from_str(&id);
        let block = handler(move |found| {
            let next = move |r: Result<Retained<AnyObject>, String>| match r {
                Ok(l) => {
                    have.push(l);
                    compile(lists, have, done);
                }
                Err(e) => done(Err(e)),
            };
            match (found, json) {
                (Err(_), Some(json)) => {
                    let (name, rules, start) = (NSString::from_str(&id), NSString::from_str(&json), std::time::Instant::now());
                    drop(json);
                    let block = handler(move |r| {
                        crate::log::line("blocking", format!("compiled {id} in {} ms{}", start.elapsed().as_millis(), r.as_ref().err().map(|e| format!(": {e}")).unwrap_or_default()));
                        next(r);
                    });
                    unsafe {
                        let _: () = msg_send![&*store(), compileContentRuleListForIdentifier: &*name, encodedContentRuleList: &*rules, completionHandler: &*block];
                    }
                }
                (found, _) => next(found),
            }
        });
        unsafe {
            let _: () = msg_send![&*store(), lookUpContentRuleListForIdentifier: &*name, completionHandler: &*block];
        }
    }

    /// Puts what was built to use for pages from now on. `done` hears why when WebKit refuses it (what was in use stays).
    pub fn install(built: Built, done: impl FnOnce(Result<(), String>) + 'static) {
        let Built { lists, pages, compiled } = built;
        let new = lists.iter().any(|l| l.1.is_some());
        let pages = std::sync::Arc::new(pages);
        // Pages need no compiling: scriptlets are ready for the first tab.
        set_pages(&pages);
        compile(lists.into(), Vec::new(), Box::new(move |r| done(r.map(|l| {
            LISTS.set(l);
            if new {
                remove_old(&compiled);
                std::thread::spawn(move || super::keep(&compiled, &pages));
            }
        }))));
    }

    /// At launch, before the first page: the lists that the last launch compiled, so pages that open with the window are
    /// covered too. WebKit answers in milliseconds, while the first page's connection is being made; nothing waits for it.
    pub fn look_up_early() {
        let Some(ids) = super::last_ids() else { return };
        compile(ids.into_iter().map(|i| (i, None)).collect(), Vec::new(), Box::new(|r| {
            let (Ok(lists), true) = (r, LISTS.with_borrow(Vec::is_empty)) else { return };
            LISTS.set(lists);
            let open: Vec<Retained<AnyObject>> = GIVEN.with_borrow(|all| all.values().filter(|g| g.lists).filter_map(|g| g.controller.load()).collect());
            crate::log::verbose("blocking", format!("the last launch's lists are in place for {} pages", open.len()));
            open.iter().for_each(|c| give_lists(c, true));
        }));
    }

    fn set_pages(pages: &std::sync::Arc<super::Pages>) {
        if let Ok(mut n) = super::NOW.write() {
            let n = n.get_or_insert_with(super::Now::default);
            n.pages = pages.clone();
            n.engine = None;
        }
    }

    /// Lists compiled earlier that nothing uses now.
    fn remove_old(keep: &Compiled) {
        // Where versions up to 0.1.7xx kept their one list.
        let first = super::dir().join("compiled.hash");
        if std::fs::remove_file(&first).is_ok() {
            let _ = std::fs::remove_file(super::dir().join("input.hash"));
            let nothing = block2::RcBlock::new(|_: *mut AnyObject| {});
            unsafe {
                let usual: Retained<AnyObject> = msg_send![class!(WKContentRuleListStore), defaultStore];
                let _: () = msg_send![&*usual, removeContentRuleListForIdentifier: &*NSString::from_str("valerie-blocklist"), completionHandler: &*nothing];
            }
        }
        let keep = keep.ids.clone();
        let block = block2::RcBlock::new(move |ids: *mut AnyObject| {
            let Some(ids) = (unsafe { Retained::retain(ids.cast::<objc2_foundation::NSArray<NSString>>()) }) else { return };
            for id in ids.iter().filter(|i| i.to_string().starts_with("valerie-") && !keep.contains(&i.to_string())) {
                let nothing = block2::RcBlock::new(|_: *mut AnyObject| {});
                let _: () = unsafe { msg_send![&*store(), removeContentRuleListForIdentifier: &*id, completionHandler: &*nothing] };
            }
        });
        let _: () = unsafe { msg_send![&*store(), getAvailableContentRuleListIdentifiers: &*block] };
    }

    /// Gives a page's controller the rule lists, or takes them away.
    fn give_lists(controller: &AnyObject, on: bool) {
        unsafe {
            let _: () = msg_send![controller, removeAllContentRuleLists];
            if on {
                LISTS.with_borrow(|l| l.iter().for_each(|l| {
                    let _: () = msg_send![controller, addContentRuleList: &**l];
                }));
            }
        }
    }

    fn with_given<R>(controller: &AnyObject, f: impl FnOnce(&mut Given) -> R) -> R {
        GIVEN.with_borrow_mut(|all| {
            let key = controller as *const _ as usize;
            if all.get(&key).is_none_or(|g| g.controller.load().is_none()) {
                all.retain(|_, g| g.controller.load().is_some());
                all.insert(key, Given { controller: Weak::new(controller), lists: false, scripts: HashMap::new() });
            }
            f(all.get_mut(&key).expect("just added"))
        })
    }

    /// A page configuration's controller, before its web view exists.
    pub fn prepare(controller: &AnyObject) {
        if super::now(|n| n.on).unwrap_or(false) {
            give_lists(controller, true);
            with_given(controller, |g| g.lists = true);
        }
    }

    /// Brings a page's rules up to date after the lists or the sites where blocking is off changed.
    pub fn apply(wv: &WebView) {
        let controller = wv.manager();
        let on = super::on_for(&wv.url().unwrap_or_default());
        give_lists(&controller, on);
        with_given(&controller, |g| {
            g.lists = on;
            // Made from what the lists said before.
            g.scripts.drain().for_each(|(_, s)| take_script(&controller, s));
        });
    }

    fn take_script(controller: &AnyObject, script: Option<Retained<AnyObject>>) {
        let Some(s) = script else { return };
        unsafe {
            let can: bool = msg_send![controller, respondsToSelector: sel!(_removeUserScript:)];
            if can {
                let _: () = msg_send![controller, _removeUserScript: &*s];
            }
        }
    }

    fn controller_of(view: &AnyObject) -> Retained<AnyObject> {
        unsafe {
            let configuration: Retained<AnyObject> = msg_send![view, configuration];
            msg_send![&*configuration, userContentController]
        }
    }

    /// A page or iframe is about to open: rules on or off for its site, and the site's scripts in place before it starts.
    fn navigating(view: &AnyObject, url: &str, main: bool) {
        if !url.starts_with("http") {
            return;
        }
        let controller = controller_of(view);
        let on = if main { super::on_for(url) } else { with_given(&controller, |g| g.lists) };
        if main && with_given(&controller, |g| std::mem::replace(&mut g.lists, on)) != on {
            give_lists(&controller, on);
        }
        let host = crate::filters::host_of(url).to_ascii_lowercase();
        if !on {
            if let Some(s) = with_given(&controller, |g| g.scripts.remove(&host)) {
                take_script(&controller, s);
            }
            return;
        }
        if with_given(&controller, |g| g.scripts.contains_key(&host)) {
            return;
        }
        let script = super::page_script(url, false).map(|js| unsafe {
            let source = NSString::from_str(&js);
            let script: Retained<AnyObject> = msg_send![msg_send![class!(WKUserScript), alloc], initWithSource: &*source, injectionTime: 0isize, forMainFrameOnly: false];
            let _: () = msg_send![&*controller, addUserScript: &*script];
            script
        });
        with_given(&controller, |g| g.scripts.insert(host, script));
    }

    fn opened(view: &AnyObject) {
        BLOCKED.with_borrow_mut(|b| b.remove(&(view as *const _ as usize)));
    }

    fn blocked(view: &AnyObject, url: &str) {
        BLOCKED.with_borrow_mut(|b| {
            let b = b.entry(view as *const _ as usize).or_default();
            let mut h = std::hash::DefaultHasher::new();
            std::hash::Hash::hash(url, &mut h);
            if !b.seen.insert(std::hash::Hasher::finish(&h)) {
                return;
            }
            b.count += 1;
            if b.latest.len() == 200 {
                b.latest.pop_front();
            }
            b.latest.push_back(url.chars().take(300).collect());
        });
    }

    pub fn blocked_on(wv: &WebView) -> Blocked {
        let view = wv.webview();
        BLOCKED.with_borrow(|b| b.get(&(Retained::as_ptr(&view) as *const () as usize)).cloned().unwrap_or_default())
    }

    /// A closed view's count (another view may get its address in memory).
    pub fn listen() {
        wry::set_page_hooks(wry::PageHooks { navigating: |v, url, main| {
            if main {
                crate::platform::answered(v, 0);
            }
            navigating(v, url, main)
        }, opened: |v| opened(v), resubmitting: crate::platform::resubmitting, blocked: |v, url| blocked(v, url), stuck: |v| crate::app::stuck::said(v as *const _ as usize), showing: crate::platform::showing, answered: crate::platform::answered });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn read(list: &str) -> Filters {
        let mut f = Filters::default();
        f.add(&format!("[Adblock]\n{list}"));
        f.finish();
        f
    }

    /// The lists as parsed JSON.
    fn rules(list: &str) -> Vec<Vec<Value>> {
        webkit_rules(&read(list)).iter().map(|l| serde_json::from_str(l).unwrap()).collect()
    }

    #[test]
    fn the_phones_list_is_valid_json_with_an_allow_list() {
        let j: Value = serde_json::from_str(&rules_json(&["a.com".into(), "a.com".into()], &["ok.org".into()])).unwrap();
        let rules = j.as_array().unwrap();
        assert_eq!(rules.len(), 3);
        assert_eq!(rules[0]["trigger"]["url-filter"], "^[^:]+://+([^:/]+\\.)?a\\.com[:/]");
        assert_eq!(rules[2]["action"]["type"], "ignore-previous-rules");
    }

    #[test]
    fn request_filters_become_webkit_rules() {
        let r = &rules("||ads.example.com^\n||track.net^$third-party,script\n/banner/*\n@@||ads.example.com/ok^\n/regex[0-9]{2}/\n||x.com^$~script,~image,domain=a.com\n")[0];
        let filter = |i: usize| r[i]["trigger"]["url-filter"].as_str().unwrap().to_string();
        assert_eq!(filter(0), "^[^:]+://+([^:/]+\\.)?ads\\.example\\.com[:/]");
        assert_eq!(r[1]["trigger"]["load-type"], json!(["third-party"]));
        assert_eq!(r[1]["trigger"]["resource-type"], json!(["script"]));
        assert_eq!(filter(2), "/banner/");
        assert_eq!(filter(3), "regex[0-9][0-9]");
        let kinds = r[4]["trigger"]["resource-type"].as_array().unwrap();
        assert!(!kinds.contains(&json!("script")) && !kinds.contains(&json!("image")) && kinds.contains(&json!("fetch")) && kinds.contains(&json!("document")));
        assert_eq!(r[4]["trigger"]["if-domain"], json!(["*a.com"]));
        assert_eq!((r[5]["action"]["type"].as_str(), filter(5).as_str()), (Some("ignore-previous-rules"), "^[^:]+://+([^:/]+\\.)?ads\\.example\\.com/ok"));
        // Pages that you open yourself.
        assert_eq!(r[6]["trigger"]["load-context"], json!(["top-frame"]));
        assert_eq!(r.len(), 7);
    }

    #[test]
    fn a_filter_never_grows_to_more_than_it_said() {
        // Sites that can't be read, options that can't be done, and things only another browser has.
        for f in ["*$domain=/x[0-9]/", "||a.com^$removeparam=x", "||a.com^$csp=script-src 'none'", "||a.com^$replace=/a$b/c/", "||a.com^$header=x:y", "*$script", "*", "@@||a.com^$redirect-rule=noopjs",
            "||a.com^$method=post", "||a.com^$redirect-rule=noopjs", "||a.com^$popup"] {
            let r = rules(f);
            assert!(r[0].iter().all(|r| r["trigger"]["load-context"] == json!(["top-frame"])), "{f}: {r:?}");
        }
    }

    #[test]
    fn exceptions_important_and_badfilter() {
        let r = &rules("||a.com^\n||b.com^$important\n@@||a.com/ok\n||c.com^\n||c.com^$badfilter\n||d.com^$3p\n||d.com^$badfilter,third-party\n||bad.org^$doc\n@@||fine.org^$document\n")[0];
        let line = |r: &Value| format!("{} {}", r["action"]["type"].as_str().unwrap(), r["trigger"]["url-filter"].as_str().unwrap().replace("^[^:]+://+([^:/]+\\.)?", "||"));
        assert_eq!(r.iter().map(line).collect::<Vec<_>>(), [
            "block ||a\\.com[:/]", "ignore-previous-rules ||a\\.com/ok", "block ||b\\.com[:/]", "ignore-previous-rules .*", "block ||bad\\.org[:/]", "ignore-previous-rules .*"]);
        assert_eq!(r[4]["trigger"]["resource-type"], json!(["document"]));
        assert_eq!(r[5]["trigger"]["if-top-url"], json!(["^[^:]+://+([^:/]+\\.)?fine\\.org[:/]"]));
    }

    #[test]
    fn sites_left_out_are_let_through_right_after_their_rule() {
        let r = &rules("*$script,3p,denyallow=cdn.net|x.org,domain=a.com\n||z.com^\n*$image,domain=a.com|~b.a.com\n||q.com^$domain=google.*\n")[0];
        assert_eq!(r[0]["trigger"]["resource-type"], json!(["script"]));
        assert_eq!(r[1]["trigger"], json!({ "url-filter": "^[^:]+://+([^:/]+\\.)?cdn\\.net[:/]", "resource-type": ["script"], "if-domain": ["*a.com"] }));
        assert_eq!(r[2]["action"]["type"], "ignore-previous-rules");
        assert_eq!((&r[3]["trigger"]["if-domain"], &r[4]["trigger"]["if-domain"]), (&json!(["*a.com"]), &json!(["*b.a.com"])));
        assert_eq!(r[5]["trigger"]["url-filter"], "^[^:]+://+([^:/]+\\.)?z\\.com[:/]");
        assert!(r[6]["trigger"]["if-top-url"][0].as_str().unwrap().contains("google\\.[a-z]+"));
    }

    #[test]
    fn hiding_rules_mind_their_exceptions() {
        let l = rules(".x\n##.ad-box\n##.promo\nshop.com#@#.promo\n~news.com##.side\nexample.org##.top\nexample.org##.low\ngoogle.*##.g\nz.com##div:has-text(Ad)\n##.gone\n#@#.gone\n@@||plain.org^$generichide\n@@||bare.org^$elemhide\n");
        let r = l.last().unwrap();
        let sel = |i: usize| r[i]["action"]["selector"].as_str().unwrap_or("-").to_string();
        assert_eq!(sel(0), ".ad-box");
        assert_eq!((sel(1).as_str(), &r[1]["trigger"]["unless-domain"]), (".side", &json!(["*news.com"])));
        assert_eq!((sel(2).as_str(), &r[2]["trigger"]["unless-domain"]), (".promo", &json!(["*shop.com"])));
        assert_eq!(r[3]["trigger"]["url-filter"], "^[^:]+://+([^:/]+\\.)?plain\\.org[:/]");
        assert_eq!((sel(4).as_str(), &r[4]["trigger"]["if-domain"]), (".top,.low", &json!(["*example.org"])));
        assert_eq!(r[5]["trigger"]["url-filter"], "^[^:]+://+([^:/]+\\.)?bare\\.org[:/]");
        assert_eq!(r.len(), 6);
        // What's left for the page script.
        let p = Pages::new(&read("google.*##.g\nz.com##div:has-text(Ad)\nexample.org##.top\n"), false);
        assert_eq!(p.page("https://www.google.co.uk/x").css, ".g{display:none!important}\n");
        assert_eq!(p.page("https://z.com/").steps.len(), 1);
        assert_eq!(p.page("https://example.org/"), PageFilters::default());
    }

    #[test]
    fn your_own_rules() {
        let rule = |block: &str, site: &str| crate::config::NetRule { block: block.into(), site: site.into(), ..Default::default() };
        let r = &rules(&user_rules(&[rule("https://*.tracker.io/pixel*", "news.com")]))[0];
        assert_eq!(r[0]["trigger"]["url-filter"], "^https://.*\\.tracker\\.io/pixel");
        assert_eq!(r[0]["trigger"]["if-domain"], json!(["*news.com"]));
        for ok in ["||a.com^", "||a.com^$image", "@@||a.com^", "/ads[0-9]+/"] {
            assert!(usable_rule(&rule(ok, "")), "{ok}");
        }
        for bad in ["*", "||a.com^$csp=x", r"/(?=x)/"] {
            assert!(!usable_rule(&rule(bad, "")), "{bad}");
        }
    }

    #[test]
    fn fraud_checks_win_over_trackers() {
        let f = read(&format!("||beacon.riskified.com^\n||forter.com^$third-party\n{}", FRAUD_CHECKS));
        let e = Engine::new(f);
        let r = Request { url: "https://beacon.riskified.com/?shop=x", page: "https://kalshi.com/", from: "https://kalshi.com/", kind: Kind::Script };
        assert_eq!(e.decide(&r), Decision::Allow);
        assert!(FRAUD_CHECKS.lines().all(|l| l.starts_with("@@||") || l.starts_with(['!', '['])), "only exceptions");
    }

    #[test]
    fn selectors_for_one_attribute_go_together() {
        let all = [".ad", "a[href^=\"https://a.example/\"]", "a[href^='http://b.example/?x=[1]']", "a[href*=\"ads\"]", "a[href^=\"https://a.example/\"] > img", "div[id^=\"ad\"][class]", "[data-ad]", "[data-ad=\"1\"]"];
        assert_eq!(
            grouped(&all),
            [".ad", "a[href^=\"https://a.example/\"] > img", "div[id^=\"ad\"][class]", "[data-ad]:is([data-ad],[data-ad=\"1\"])", "a[href*=\"ads\"]", "a[href^=\"http\"]:is([href^=\"https://a.example/\"],[href^='http://b.example/?x=[1]'])"]
        );
    }

    #[test]
    fn page_scripts_check_their_site() {
        set(true, vec!["docs.google.com".into()], true, Settings::default());
        let js = page_script("https://www.youtube.com/watch?v=x", false).unwrap();
        assert!(js.starts_with("(() => { if (location.hostname !== \"www.youtube.com\") return;"));
        assert!(page_script("https://example.com/", false).is_none());
        assert!(page_script("file:///x", false).is_none());
        assert!(on_for("https://example.com/") && !on_for("https://docs.google.com/x") && !on_for("https://a.docs.google.com/"));
        for f in ["filters.js", "youtube-ads.js"].map(crate::app::ui) {
            assert!(!f.contains("innerHTML") && !f.contains("ipc"));
        }
    }

    /// `BLOCKLISTS=<folder of lists> BLOCKLIST_OUT=<folder> cargo test --release write_webkit_lists -- --ignored --nocapture`:
    /// the JSON for each list, for trying out WebKit's compiler, and how long everything takes.
    #[test]
    #[ignore]
    fn write_webkit_lists() {
        let (Ok(from), Ok(to)) = (std::env::var("BLOCKLISTS"), std::env::var("BLOCKLIST_OUT")) else { return };
        let mut f = Filters::default();
        let mut files: Vec<_> = std::fs::read_dir(from).unwrap().flatten().map(|e| e.path()).collect();
        files.sort();
        let t = std::time::Instant::now();
        for p in files {
            f.add(&String::from_utf8_lossy(&std::fs::read(p).unwrap()));
        }
        f.add(FRAUD_CHECKS);
        f.finish();
        println!("read in {:?}: {} hosts, {} nets, {} cosmetics, {} no-hide", t.elapsed(), f.hosts.len(), f.nets.len(), f.cosmetics.len(), f.no_hide.len());
        let t = std::time::Instant::now();
        let lists = webkit_rules(&f);
        println!("written in {:?}", t.elapsed());
        for (i, l) in lists.iter().enumerate() {
            let n = serde_json::from_str::<Value>(l).unwrap().as_array().unwrap().len();
            assert!(n <= MAX_RULES);
            println!("list {i}: {n} rules, {} KB", l.len() / 1024);
            std::fs::write(format!("{to}/{i}.json"), l).unwrap();
        }
        let pages = Pages::new(&f, false);
        let bytes = serde_json::to_vec(&pages).unwrap();
        let t = std::time::Instant::now();
        let back: Pages = serde_json::from_slice(&bytes).unwrap();
        println!("pages.json {} KB, read in {:?}", bytes.len() / 1024, t.elapsed());
        let t = std::time::Instant::now();
        let p = back.page("https://www.nytimes.com/");
        println!("one page's filters in {:?} ({} bytes of css, {} steps, {} scripts)", t.elapsed(), p.css.len(), p.steps.len(), p.scripts.len());
        let t = std::time::Instant::now();
        let e = Engine::new(f);
        println!("engine in {:?}", t.elapsed());
        let t = std::time::Instant::now();
        let mut blocked = 0;
        for i in 0..1000 {
            let url = ["https://securepubads.g.doubleclick.net/tag/js/gpt.js", "https://static01.nyt.com/vi-assets/main.js", "https://www.google-analytics.com/analytics.js", "https://example.com/a/b.png?x=1"][i % 4];
            blocked += (e.decide(&Request { url, page: "https://www.nytimes.com/", from: "https://www.nytimes.com/", kind: Kind::Script }) != Decision::Allow) as u32;
        }
        println!("1000 decisions in {:?}, {blocked} blocked", t.elapsed());
        assert_eq!(blocked, 500);
    }
}
