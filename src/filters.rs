//! Ad-blocking filter lists: reads hosts files and Adblock/uBlock syntax, and says what to do with a request and what to
//! add to a page. Knows nothing about any engine: `blocking.rs` turns the same filters into WebKit's rules, and an engine
//! that asks about each request (Chromium) calls `blocking::decide` and `blocking::page`.
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

/// What is being loaded.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[allow(dead_code)] // WebKit sorts requests into kinds itself; an engine that asks names them.
pub enum Kind {
    /// A page in a tab.
    Document,
    /// A page inside a page (iframe).
    Frame,
    Script,
    Image,
    Style,
    Font,
    Media,
    /// fetch() and XMLHttpRequest.
    Xhr,
    WebSocket,
    /// Beacons and `<a ping>`.
    Ping,
    Object,
    Other,
    /// A page in a window that a page opened.
    Popup,
}

impl Kind {
    pub const fn bit(self) -> u16 {
        1 << self as u16
    }
}

const EVERY_KIND: u16 = (1 << 13) - 1;
/// What a filter that names no kinds applies to: everything but pages themselves.
pub const USUAL_KINDS: u16 = EVERY_KIND & !Kind::Document.bit() & !Kind::Popup.bit();

/// One request, for `Engine::decide`.
#[derive(Clone, Copy, Debug)]
#[allow(dead_code)]
pub struct Request<'a> {
    pub url: &'a str,
    /// The address of the page in the tab.
    pub page: &'a str,
    /// The address of the page or iframe that asks (the same as `page` when there's no iframe).
    pub from: &'a str,
    pub kind: Kind,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[allow(dead_code)]
pub enum Decision {
    Allow,
    Block,
    /// Answer with this instead of loading it, so scripts that wait for it carry on.
    Redirect(Stand),
}

/// A harmless stand-in for something blocked.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Stand {
    pub mime: &'static str,
    pub body: &'static [u8],
}

/// Which sites a filter is for: hosts ("example.com", with its subdomains) or any ending ("google.*").
#[derive(Clone, Debug, Default, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct Sites {
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub yes: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub no: Vec<String>,
}

impl Sites {
    /// None when it named sites and none of them can be understood: the filter must not turn into one for every site.
    pub fn parse(list: &str, sep: char) -> Option<Sites> {
        let (mut s, mut lost) = (Sites::default(), false);
        for d in list.split(sep).map(str::trim).filter(|d| !d.is_empty()) {
            let (no, d) = d.strip_prefix('~').map_or((false, d), |d| (true, d));
            let bare = d.strip_suffix(".*").unwrap_or(d);
            if bare.is_empty() || !bare.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-' | b'_')) {
                lost |= !no;
                continue;
            }
            if no { s.no.push(d.to_ascii_lowercase()) } else { s.yes.push(d.to_ascii_lowercase()) }
        }
        s.yes.sort_unstable();
        s.no.sort_unstable();
        (!lost || !s.yes.is_empty()).then_some(s)
    }

    pub fn everywhere(&self) -> bool {
        self.yes.is_empty() && self.no.is_empty()
    }

    /// The most specific entry wins, so "a.com,~news.a.com" leaves news.a.com out.
    pub fn covers(&self, host: &str) -> bool {
        let best = |l: &[String]| l.iter().filter(|e| site_matches(e, host)).map(|e| e.len()).max();
        match (best(&self.yes), best(&self.no)) {
            (_, None) => self.yes.is_empty() || best(&self.yes).is_some(),
            (None, Some(_)) => false,
            (Some(y), Some(n)) => y > n,
        }
    }
}

/// Whether `host` is `site` or below it; "google.*" is google with any public ending.
pub fn site_matches(site: &str, host: &str) -> bool {
    match site.strip_suffix(".*") {
        Some(name) => names_for(host).any(|n| n.strip_suffix(".*") == Some(name)),
        None => host.strip_suffix(site).is_some_and(|rest| rest.is_empty() || rest.ends_with('.')),
    }
}

/// How many labels the public ending of a host has: 2 for bbc.co.uk, else 1.
fn ending_labels(parts: &[&str]) -> usize {
    let n = parts.len();
    if n >= 3 && parts[n - 1].len() == 2 && matches!(parts[n - 2], "co" | "com" | "org" | "net" | "ac" | "gov" | "edu" | "ne" | "or") { 2 } else { 1 }
}

/// The part of a host that one owner has: ads.example.co.uk → example.co.uk.
pub fn base_domain(host: &str) -> &str {
    if host.parse::<std::net::IpAddr>().is_ok() {
        return host;
    }
    let parts: Vec<&str> = host.split('.').collect();
    let keep = (ending_labels(&parts) + 1).min(parts.len());
    let len: usize = parts[parts.len() - keep..].iter().map(|p| p.len() + 1).sum::<usize>() - 1;
    &host[host.len() - len..]
}

/// Every name a filter could know a host by: "a.b.com", "b.com", "com", "a.b.*", "b.*".
fn names_for(host: &str) -> impl Iterator<Item = String> + '_ {
    let parts: Vec<&str> = host.split('.').collect();
    let entity = host[..host.len().saturating_sub(parts[parts.len() - ending_labels(&parts).min(parts.len())..].iter().map(|p| p.len() + 1).sum::<usize>())].to_string();
    let whole = (0..parts.len()).map(move |i| parts[i..].join("."));
    let any: Vec<String> = if entity.is_empty() { vec![] } else {
        let e: Vec<&str> = entity.split('.').collect();
        (0..e.len()).map(|i| format!("{}.*", e[i..].join("."))).collect()
    };
    whole.chain(any)
}

pub fn host_of(url: &str) -> &str {
    let rest = url.split_once("://").map_or("", |x| x.1);
    let rest = &rest[..rest.find(['/', '?', '#']).unwrap_or(rest.len())];
    let rest = rest.rsplit_once('@').map_or(rest, |x| x.1);
    if rest.starts_with('[') { return rest }
    rest.split(':').next().unwrap_or("")
}

/// Domains from a hosts file ("0.0.0.0 ads.example.com") or a plain one-domain-per-line list.
pub fn parse_hosts(text: &str) -> Vec<String> {
    text.lines()
        .filter_map(|l| {
            let l = l.split('#').next()?.trim();
            let mut parts = l.split_whitespace();
            let first = parts.next()?;
            let domain = match parts.next() {
                Some(d) if matches!(first, "0.0.0.0" | "127.0.0.1" | "::" | "::1") => d,
                Some(_) => return None,
                None => first,
            };
            let d = domain.trim_end_matches('.').to_ascii_lowercase();
            let valid = d.contains('.')
                && !matches!(d.as_str(), "localhost" | "localhost.localdomain" | "broadcasthost" | "local" | "0.0.0.0")
                && d.chars().all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '-' || c == '_');
            valid.then_some(d)
        })
        .collect()
}

/// Whether a list is in Adblock filter syntax (EasyList and the like) rather than a hosts file.
pub fn is_adblock(text: &str) -> bool {
    let first = text.lines().map(str::trim).find(|l| !l.is_empty()).unwrap_or("");
    first.starts_with("[Adblock") || text.lines().take(400).any(|l| l.starts_with("||") || l.contains("##"))
}

/// The address part of a filter.
#[derive(Clone, Debug, PartialEq)]
pub enum Pattern {
    /// "||ads.example.com^": this host and everything below it.
    Host(String),
    /// Adblock's own wildcards.
    Text(String),
    Regex(crate::filter_regex::Regex),
}

/// One filter for requests.
#[derive(Clone, Debug, PartialEq)]
pub struct Net {
    pub pattern: Pattern,
    pub exception: bool,
    pub important: bool,
    pub match_case: bool,
    /// Some(true): only requests to another site; Some(false): only to the page's own.
    pub third_party: Option<bool>,
    pub kinds: u16,
    pub sites: Sites,
    /// Where the request goes ($to=, and $denyallow= as places left out).
    pub to: Sites,
    pub redirect: Option<String>,
    /// Doesn't block; says what to answer with when something else blocks ($redirect-rule=).
    pub redirect_only: bool,
}

/// A step of a hiding rule that CSS can't express, in the order it's applied.
#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum Step {
    /// Elements matching this selector (inside the ones found so far).
    Css(String),
    /// A test or a move: has-text, upward, matches-css, …
    Do(String, String),
    /// Elements that contain (`has`) or don't (`not`) what the inner steps find.
    Inside(bool, Vec<Step>),
}

/// Something added to a page.
#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum Extra {
    Hide(String),
    /// Selector and the CSS it gets.
    Style(String, String),
    /// Steps, then what to do with the elements: hide, remove, style, remove-attr, remove-class (and its argument).
    Steps(Vec<Step>, String, String),
    /// A scriptlet by its full name, and its arguments. No name: every scriptlet (only as an exception).
    Script(String, Vec<String>),
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Cosmetic {
    pub sites: Sites,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub exception: bool,
    pub extra: Extra,
}

/// Pages where hiding is off: `$generichide`, `$specifichide`, `$elemhide`.
#[derive(Clone, Debug, PartialEq)]
pub struct NoHide {
    pub net: Net,
    pub generic: bool,
    pub specific: bool,
}

/// Everything read from the lists.
#[derive(Default, Debug)]
pub struct Filters {
    /// Hosts blocked whatever they're asked for.
    pub hosts: Vec<String>,
    pub nets: Vec<Net>,
    pub cosmetics: Vec<Cosmetic>,
    pub no_hide: Vec<NoHide>,
    bad: Vec<Net>,
}

impl Filters {
    /// Adds a list, either a hosts file or Adblock syntax. Call `finish` after the last one.
    pub fn add(&mut self, text: &str) {
        if !is_adblock(text) {
            self.hosts.extend(parse_hosts(text));
            return;
        }
        // "!#if" blocks: whether each one we're in applies.
        let mut ifs: Vec<bool> = Vec::new();
        for line in text.lines().map(str::trim) {
            if let Some(directive) = line.strip_prefix("!#") {
                if let Some(test) = directive.strip_prefix("if ") {
                    ifs.push(condition(test));
                } else if directive.starts_with("else") {
                    if let Some(last) = ifs.last_mut() {
                        *last = !*last;
                    }
                } else if directive.starts_with("endif") {
                    ifs.pop();
                }
                continue;
            }
            if line.is_empty() || line.starts_with(['!', '[']) || line.starts_with("# ") || ifs.contains(&false) {
                continue;
            }
            self.line(line);
        }
    }

    fn line(&mut self, line: &str) {
        if let Some((sites, mark, body)) = split_cosmetic(line) {
            self.cosmetics.extend(cosmetic(sites, mark, body));
            return;
        }
        match net(line) {
            Some(Parsed::Net(n)) => match (&n.pattern, n.plain()) {
                (Pattern::Host(h), true) => self.hosts.push(h.clone()),
                _ => self.nets.push(n),
            },
            Some(Parsed::Bad(n)) => self.bad.push(n),
            Some(Parsed::NoHide(n)) => self.no_hide.push(n),
            None => {}
        }
    }

    /// Takes out duplicates and what a `$badfilter` cancels.
    pub fn finish(&mut self) {
        self.hosts.sort_unstable();
        self.hosts.dedup();
        let bad = std::mem::take(&mut self.bad);
        let hosts: HashSet<&str> = bad.iter().filter(|n| n.plain()).filter_map(|n| if let Pattern::Host(h) = &n.pattern { Some(h.as_str()) } else { None }).collect();
        self.hosts.retain(|h| !hosts.contains(h.as_str()));
        self.nets.retain(|n| !bad.contains(n));
    }
}

impl Net {
    /// Blocks its host outright, with no conditions.
    fn plain(&self) -> bool {
        !self.exception && !self.important && self.third_party.is_none() && self.kinds == USUAL_KINDS && self.redirect.is_none() && self.sites.everywhere() && self.to.everywhere()
    }

    /// Whether the address part alone fits everything.
    pub fn any_address(&self) -> bool {
        matches!(&self.pattern, Pattern::Text(p) if p.trim_matches(['*', '|', '^']).is_empty() || matches!(p.trim_matches('|'), "http://" | "https://" | "://" | "http*://"))
    }
}

/// What `!#if` conditions say here: names uBlock Origin documents, answered for this browser.
fn condition(test: &str) -> bool {
    test.split("||").any(|any| {
        any.split("&&").all(|t| {
            let t = t.trim().trim_matches(['(', ')']).trim();
            let (no, name) = t.strip_prefix('!').map_or((false, t), |n| (true, n.trim()));
            matches!(name, "ext_ublock" | "env_safari" | "true") != no
        })
    })
}

/// "sites##selector" → (sites, "##", selector). None for request filters.
fn split_cosmetic(line: &str) -> Option<(&str, &str, &str)> {
    let mut from = 0;
    while let Some(i) = line[from..].find('#').map(|i| i + from) {
        let rest = &line[i..];
        for mark in ["##", "#@#", "#?#", "#@?#", "#$#", "#@$#", "#%#", "#@%#", "#$?#", "#@$?#"] {
            if rest.starts_with(mark) {
                let sites = &line[..i];
                // A "#" further along an address isn't a separator.
                let ok = sites.starts_with('/') || !sites.contains(['/', '|', '$', '=', '^', ' ']);
                return ok.then(|| (sites, mark, line[i + mark.len()..].trim()));
            }
        }
        from = i + 1;
    }
    None
}

fn cosmetic(sites: &str, mark: &str, body: &str) -> Option<Cosmetic> {
    // The other marks are AdGuard's and Adblock Plus's own languages.
    if !matches!(mark, "##" | "#@#" | "#?#" | "#@?#") || body.is_empty() || body.starts_with('^') || sites.contains(">>") || sites.starts_with('/') {
        return None;
    }
    let sites = Sites::parse(sites, ',')?;
    let exception = mark.contains('@');
    let extra = if let Some(js) = body.strip_prefix("+js(").and_then(|b| b.strip_suffix(')')) {
        let mut args = split_args(js);
        let name = if args.is_empty() { String::new() } else { args.remove(0) };
        if name.is_empty() {
            if !exception { return None }
            Extra::Script(String::new(), vec![])
        } else {
            Extra::Script(scriptlet_name(name.trim_end_matches(".js"))?.to_string(), args)
        }
    } else {
        selector(&body.replace(":-abp-has(", ":has(").replace(":-abp-contains(", ":has-text("))?
    };
    Some(Cosmetic { sites, exception, extra })
}

/// The scriptlets `ui/filters.js` has, with the other names lists use for them.
fn scriptlet_name(name: &str) -> Option<&'static str> {
    Some(match name {
        "set" | "set-constant" => "set-constant",
        "aopr" | "abort-on-property-read" => "abort-on-property-read",
        "aopw" | "abort-on-property-write" => "abort-on-property-write",
        "acs" | "acis" | "abort-current-script" | "abort-current-inline-script" => "abort-current-script",
        "aost" | "abort-on-stack-trace" => "abort-on-stack-trace",
        "json-prune" => "json-prune",
        "json-prune-fetch-response" => "json-prune-fetch-response",
        "json-prune-xhr-response" => "json-prune-xhr-response",
        "no-fetch-if" | "prevent-fetch" => "prevent-fetch",
        "no-xhr-if" | "prevent-xhr" => "prevent-xhr",
        "nostif" | "no-setTimeout-if" | "prevent-setTimeout" | "setTimeout-defuser" => "no-setTimeout-if",
        "nosiif" | "no-setInterval-if" | "prevent-setInterval" | "setInterval-defuser" => "no-setInterval-if",
        "norafif" | "no-requestAnimationFrame-if" | "prevent-requestAnimationFrame" => "no-requestAnimationFrame-if",
        "nano-stb" | "nano-setTimeout-booster" | "adjust-setTimeout" => "adjust-setTimeout",
        "nano-sib" | "nano-setInterval-booster" | "adjust-setInterval" => "adjust-setInterval",
        "aeld" | "addEventListener-defuser" | "prevent-addEventListener" => "prevent-addEventListener",
        "nowoif" | "window.open-defuser" | "prevent-window-open" | "no-window-open-if" => "prevent-window-open",
        "noeval" | "silent-noeval" => "noeval",
        "noeval-if" | "prevent-eval-if" => "noeval-if",
        "nowebrtc" => "nowebrtc",
        "ra" | "remove-attr" => "remove-attr",
        "rc" | "remove-class" => "remove-class",
        "set-attr" => "set-attr",
        "rmnt" | "remove-node-text" => "remove-node-text",
        "rpnt" | "replace-node-text" => "replace-node-text",
        "set-cookie" => "set-cookie",
        "remove-cookie" | "cookie-remover" => "remove-cookie",
        "set-local-storage-item" => "set-local-storage-item",
        "set-session-storage-item" => "set-session-storage-item",
        "href-sanitizer" => "href-sanitizer",
        "refresh-defuser" | "prevent-refresh" => "prevent-refresh",
        _ => return None,
    })
}

/// Scriptlet arguments: split at commas, except escaped ones and those in a quoted argument.
fn split_args(s: &str) -> Vec<String> {
    let (mut args, mut rest) = (Vec::new(), s);
    loop {
        rest = rest.trim_start();
        if let Some(q) = rest.chars().next().filter(|c| matches!(c, '\'' | '"' | '`')) {
            // Quoted only if the closing quote is followed by a comma or the end.
            let end = rest[1..].match_indices(q).map(|(i, _)| i + 1).find(|&i| {
                !rest[..i].ends_with('\\') && (rest[i + 1..].trim_start().starts_with(',') || rest[i + 1..].trim().is_empty())
            });
            if let Some(end) = end {
                args.push(rest[1..end].to_string());
                match rest[end + 1..].trim_start().strip_prefix(',') {
                    Some(r) => { rest = r; continue }
                    None => return args,
                }
            }
        }
        let (mut out, mut chars, mut cut) = (String::new(), rest.char_indices().peekable(), None);
        while let Some((i, c)) = chars.next() {
            match c {
                '\\' if chars.peek().is_some_and(|x| x.1 == ',') => { out.push(','); chars.next(); }
                ',' => { cut = Some(i); break }
                c => out.push(c),
            }
        }
        args.push(out.trim().to_string());
        match cut {
            Some(i) => rest = &rest[i + 1..],
            None => {
                if args.len() == 1 && args[0].is_empty() { args.clear() }
                return args;
            }
        }
    }
}

const STEPS: &[&str] = &["has-text", "upward", "xpath", "matches-path", "matches-css", "matches-css-before", "matches-css-after", "matches-attr", "min-text-length"];
const ENDS: &[&str] = &["remove", "style", "remove-attr", "remove-class"];

/// Everything from the "(" at the start of `s` to the ")" that closes it: (inside, after).
fn inside(s: &str) -> Option<(&str, &str)> {
    let (mut depth, mut quote, mut escaped) = (0, None, false);
    // A regular expression may hold brackets that don't pair up; it ends at "/)" or "/i)".
    let regex = s.starts_with("(/");
    if regex {
        for end in ["/)", "/i)", "/u)", "/iu)"] {
            if let Some(i) = s[2..].find(end).map(|i| i + 2 + end.len() - 1) {
                return Some((&s[1..i], &s[i + 1..]));
            }
        }
    }
    for (i, c) in s.char_indices() {
        if escaped { escaped = false; continue }
        match c {
            '\\' => escaped = true,
            q @ ('"' | '\'') if quote.is_none() => quote = Some(q),
            q if Some(q) == quote => quote = None,
            _ if quote.is_some() => {}
            '(' => depth += 1,
            ')' => {
                depth -= 1;
                if depth == 0 { return Some((&s[1..i], &s[i + 1..])) }
            }
            _ => {}
        }
    }
    None
}

/// A selector as CSS when it is CSS, else as steps.
fn selector(s: &str) -> Option<Extra> {
    if plain_css(s) {
        return Some(Extra::Hide(s.to_string()));
    }
    let (steps, end) = steps(s)?;
    let (act, arg) = end.unwrap_or(("hide".into(), String::new()));
    match (&steps[..], act.as_str()) {
        ([Step::Css(css)], "style") => Some(Extra::Style(css.clone(), arg)).filter(|_| !matches!(&steps[0], Step::Css(c) if c.is_empty())),
        ([], _) => None,
        _ => Some(Extra::Steps(steps, act, arg)),
    }
}

type End = Option<(String, String)>;

fn steps(s: &str) -> Option<(Vec<Step>, End)> {
    let (mut out, mut css, mut rest): (Vec<Step>, String, &str) = (Vec::new(), String::new(), s);
    let push_css = |out: &mut Vec<Step>, css: &mut String| {
        let c = css.trim().to_string();
        css.clear();
        if c.is_empty() { return true }
        let ok = plain_css(c.trim_start_matches(['>', '+', '~']).trim());
        out.push(Step::Css(c));
        ok
    };
    while !rest.is_empty() {
        let c = rest.chars().next()?;
        if c == '[' || c == '"' || c == '\'' {
            // Skip attribute values, which may hold anything.
            let close = if c == '[' { ']' } else { c };
            let end = rest[1..].find(close)? + 2;
            css.push_str(&rest[..end]);
            rest = &rest[end..];
            continue;
        }
        if c == ':' {
            let name: String = rest[1..].chars().take_while(|c| c.is_ascii_alphanumeric() || *c == '-').collect();
            let after = &rest[1 + name.len()..];
            if after.starts_with('(') {
                let (arg, tail) = inside(after)?;
                if name == "watch-attr" {
                    rest = tail;
                    continue;
                }
                if ENDS.contains(&name.as_str()) {
                    return (tail.trim().is_empty() && push_css(&mut out, &mut css)).then(|| (out, Some((name, arg.to_string()))));
                }
                if STEPS.contains(&name.as_str()) {
                    if !push_css(&mut out, &mut css) { return None }
                    out.push(Step::Do(name, arg.trim().to_string()));
                    rest = tail;
                    continue;
                }
                if matches!(name.as_str(), "has" | "not") && !plain_css(arg) {
                    if !push_css(&mut out, &mut css) { return None }
                    let (inner, end) = steps(arg)?;
                    if end.is_some() || inner.is_empty() { return None }
                    out.push(Step::Inside(name == "has", inner));
                    rest = tail;
                    continue;
                }
                css.push_str(&rest[..rest.len() - tail.len()]);
                rest = tail;
                continue;
            }
        }
        css.push(c);
        rest = &rest[c.len_utf8()..];
    }
    push_css(&mut out, &mut css).then_some((out, None))
}

/// Whether a selector is CSS that WebKit and Chromium both read. One they can't read would take a whole batch with it.
pub fn plain_css(s: &str) -> bool {
    const PSEUDO: &[&str] = &["not", "is", "where", "has", "nth-child", "nth-last-child", "nth-of-type", "nth-last-of-type", "first-child", "last-child",
        "only-child", "first-of-type", "last-of-type", "only-of-type", "empty", "root", "checked", "disabled", "enabled", "hover", "link", "any-link",
        "visited", "target", "lang", "dir", "host", "scope", "before", "after"];
    let b = s.as_bytes();
    if s.trim().is_empty() || !s.is_ascii() || s.contains(['{', '}', ';']) && !s.contains('[') || s.trim_end().ends_with([',', '>', '+', '~']) || s.contains("/*") {
        return false;
    }
    let (mut stack, mut quote, mut i) = (Vec::new(), 0u8, 0);
    while i < b.len() {
        let c = b[i];
        if quote != 0 {
            if c == b'\\' { i += 1 } else if c == quote { quote = 0 }
            i += 1;
            continue;
        }
        match c {
            b'\\' => i += 1,
            b'"' | b'\'' => {
                if stack.last().is_none_or(|t| *t == b'(' && !s[..i].ends_with("lang(")) { return false }
                quote = c;
            }
            b'[' if b.get(i + 1).is_none_or(|n| !(n.is_ascii_alphabetic() || matches!(n, b'_' | b'-' | b'*' | b'\\'))) || s[i..].starts_with("[-ext") => return false,
            b'(' | b'[' => stack.push(c),
            b')' if stack.pop() != Some(b'(') => return false,
            b']' if stack.pop() != Some(b'[') => return false,
            b':' if stack.last() != Some(&b'[') => {
                let start = if b.get(i + 1) == Some(&b':') { i + 2 } else { i + 1 };
                let len = b[start..].iter().take_while(|c| c.is_ascii_alphanumeric() || **c == b'-').count();
                if !PSEUDO.contains(&&s[start..start + len]) { return false }
                if s[start + len..].starts_with("()") { return false }
                i = start + len;
                continue;
            }
            b'.' | b'#' if stack.last() != Some(&b'[') && b.get(i + 1).is_none_or(|n| !(n.is_ascii_alphabetic() || matches!(n, b'_' | b'-' | b'\\'))) => return false,
            b'%' | b'$' | b'@' | b'&' | b'!' | b'?' | b'/' | b'<' | b'^' if stack.last() != Some(&b'[') => return false,
            _ => {}
        }
        i += 1;
    }
    stack.is_empty() && quote == 0
}

enum Parsed {
    Net(Net),
    Bad(Net),
    NoHide(NoHide),
}

/// Options of request filters, to tell where they start.
const OPTIONS: &[&str] = &["third-party", "3p", "first-party", "1p", "strict3p", "strict1p", "match-case", "important", "all", "script", "image", "stylesheet", "css",
    "font", "media", "xmlhttprequest", "xhr", "subdocument", "frame", "document", "doc", "websocket", "ping", "beacon", "popup", "popunder", "other", "object",
    "object-subrequest", "domain", "from", "to", "denyallow", "badfilter", "redirect", "redirect-rule", "rewrite", "empty", "mp4", "generichide", "ghide", "elemhide",
    "ehide", "specifichide", "shide", "genericblock", "csp", "removeparam", "queryprune", "replace", "urlskip", "uritransform", "permissions", "header", "method",
    "ipaddress", "top", "cname", "reason", "inline-script", "inline-font", "webrtc", "sitekey", "app", "extension", "jsonprune", "hls", "cookie", "network", "content",
    "jsinject", "urlblock", "stealth", "removeheader", "referrerpolicy"];

/// The filter's address part and its options.
fn split_options(body: &str) -> (&str, &str) {
    let is_option = |s: &str| {
        let s = s.trim_start_matches('~');
        let name = &s[..s.find([',', '=']).unwrap_or(s.len())];
        OPTIONS.contains(&name) || (!name.is_empty() && name.bytes().all(|b| b == b'_'))
    };
    body.match_indices('$').find(|(i, _)| is_option(&body[i + 1..])).map_or((body, ""), |(i, _)| (&body[..i], &body[i + 1..]))
}

fn net(line: &str) -> Option<Parsed> {
    let (exception, body) = line.strip_prefix("@@").map_or((false, line), |b| (true, b));
    let (text, options) = split_options(body);
    // Addresses are ASCII by the time they're asked for.
    if !text.is_ascii() || text.contains(' ') {
        return None;
    }
    let mut n = Net {
        pattern: Pattern::Text(String::new()),
        exception,
        important: false,
        match_case: false,
        third_party: None,
        kinds: 0,
        sites: Sites::default(),
        to: Sites::default(),
        redirect: None,
        redirect_only: false,
    };
    let (mut not_kinds, mut bad, mut hide) = (0u16, false, None::<(bool, bool)>);
    for opt in options.split(',').map(str::trim).filter(|o| !o.is_empty()) {
        let (no, opt) = opt.strip_prefix('~').map_or((false, opt), |o| (true, o));
        let (name, value) = opt.split_once('=').unwrap_or((opt, ""));
        let kind = match name {
            "script" => Kind::Script.bit(),
            "image" => Kind::Image.bit(),
            "stylesheet" | "css" => Kind::Style.bit(),
            "font" => Kind::Font.bit(),
            "media" => Kind::Media.bit(),
            "xmlhttprequest" | "xhr" => Kind::Xhr.bit(),
            "subdocument" | "frame" => Kind::Frame.bit(),
            "document" | "doc" => Kind::Document.bit(),
            "websocket" => Kind::WebSocket.bit(),
            "ping" | "beacon" => Kind::Ping.bit(),
            "popup" | "popunder" => Kind::Popup.bit(),
            "other" => Kind::Other.bit(),
            "object" | "object-subrequest" => Kind::Object.bit(),
            "all" => EVERY_KIND,
            _ => 0,
        };
        if kind != 0 {
            if no { not_kinds |= kind } else { n.kinds |= kind }
            continue;
        }
        match name {
            "third-party" | "3p" => n.third_party = Some(!no),
            "first-party" | "1p" => n.third_party = Some(no),
            "strict3p" => n.third_party = Some(true),
            "match-case" => n.match_case = true,
            "important" => n.important = true,
            "badfilter" => bad = true,
            "reason" => {}
            _ if name.bytes().all(|b| b == b'_') => {}
            "domain" | "from" if !no => n.sites = Sites::parse(value, '|')?,
            "to" if !no => n.to = Sites::parse(value, '|')?,
            "denyallow" if !no => n.to.no.extend(Sites::parse(value, '|')?.yes),
            "redirect" | "rewrite" | "empty" | "mp4" => n.redirect = Some(if value.is_empty() { name } else { value }.to_string()),
            "redirect-rule" => (n.redirect, n.redirect_only) = (Some(value.to_string()), true),
            "generichide" | "ghide" => hide = Some((true, hide.is_some_and(|h| h.1))),
            "specifichide" | "shide" => hide = Some((hide.is_some_and(|h| h.0), true)),
            "elemhide" | "ehide" => hide = Some((true, true)),
            // Anything else changes what the filter means (rewriting, headers, methods…): leave the filter out.
            _ => return None,
        }
    }
    n.kinds = if n.kinds != 0 { n.kinds & !not_kinds } else { USUAL_KINDS & !not_kinds };
    n.pattern = if text.len() > 2 && text.starts_with('/') && text.ends_with('/') {
        Pattern::Regex(crate::filter_regex::Regex::parse(&text[1..text.len() - 1], n.match_case)?)
    } else {
        let host = text.strip_prefix("||").map(|h| h.strip_suffix('^').unwrap_or(h));
        match host.filter(|h| text.ends_with('^') && h.contains('.') && h.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-' | b'_'))) {
            Some(h) => Pattern::Host(h.to_ascii_lowercase()),
            None if n.match_case => Pattern::Text(text.to_string()),
            None => Pattern::Text(text.to_ascii_lowercase()),
        }
    };
    if bad {
        return Some(Parsed::Bad(n));
    }
    if let Some((generic, specific)) = hide {
        return exception.then_some(Parsed::NoHide(NoHide { net: n, generic, specific }));
    }
    // An exception for a stand-in only means "block it plainly".
    if exception && n.redirect.is_some() {
        return None;
    }
    // A filter that fits every address is only all right when it's limited some other way.
    if n.any_address() && n.sites.yes.is_empty() && n.to.yes.is_empty() && !exception {
        return None;
    }
    Some(Parsed::Net(n))
}

/// Whether an Adblock pattern ("||", "|", "*", "^") fits an address. Both in lower case unless the filter minds the case.
pub fn pattern_fits(pattern: &str, url: &str) -> bool {
    let u = url.as_bytes();
    if let Some(p) = pattern.strip_prefix("||") {
        let start = url.find("://").map_or(0, |i| i + 3);
        let end = url[start..].find(['/', '?', '#', ':']).map_or(url.len(), |i| start + i);
        return std::iter::once(start).chain((start..end).filter(|&i| u[i] == b'.').map(|i| i + 1)).any(|i| fits_at(p.as_bytes(), u, i));
    }
    match pattern.strip_prefix('|') {
        Some(p) => fits_at(p.as_bytes(), u, 0),
        None => {
            let p = pattern.trim_start_matches('*').as_bytes();
            match p.first() {
                None => true,
                Some(b'^') => (0..=u.len()).any(|i| fits_at(p, u, i)),
                Some(&c) => (0..u.len()).any(|i| u[i] == c && fits_at(p, u, i)),
            }
        }
    }
}

fn fits_at(p: &[u8], u: &[u8], at: usize) -> bool {
    let (mut pi, mut ui) = (0, at);
    // Where to go back to: the pattern after the last "*", and how much it has taken.
    let mut star: Option<(usize, usize)> = None;
    loop {
        let ok = match p.get(pi) {
            None => return true,
            Some(b'|') if pi + 1 == p.len() => ui == u.len(),
            Some(b'*') => {
                star = Some((pi + 1, ui));
                pi += 1;
                continue;
            }
            // "^" is any separator, or the end of the address.
            Some(b'^') => match u.get(ui) {
                None => {
                    pi += 1;
                    continue;
                }
                Some(c) => !(c.is_ascii_alphanumeric() || matches!(c, b'_' | b'.' | b'%' | b'-')),
            },
            Some(c) => u.get(ui) == Some(c),
        };
        if ok {
            if ui == u.len() { return true }
            pi += 1;
            ui += 1;
        } else {
            match star {
                Some((sp, su)) if su < u.len() => {
                    star = Some((sp, su + 1));
                    (pi, ui) = (sp, su + 1);
                }
                _ => return false,
            }
        }
    }
}

/// The filters arranged so that a request only meets the few that could fit it.
#[derive(Default)]
pub struct Engine {
    hosts: HashSet<String>,
    nets: Vec<Net>,
    by_host: HashMap<String, Vec<u32>>,
    by_word: HashMap<u64, Vec<u32>>,
    by_site: HashMap<String, Vec<u32>>,
    rest: Vec<u32>,
    pub pages: Pages,
}

fn word_hash(w: &[u8]) -> u64 {
    w.iter().fold(0xcbf29ce484222325, |h, b| (h ^ *b as u64).wrapping_mul(0x100000001b3))
}

/// The longest whole word of a pattern, which every address that it fits must hold.
fn best_word(p: &str) -> Option<u64> {
    let anchored = p.starts_with('|');
    let p = p.trim_start_matches('|').to_ascii_lowercase();
    let b = p.as_bytes();
    let word = |c: &u8| c.is_ascii_alphanumeric();
    let (mut best, mut i): (Option<&[u8]>, usize) = (None, 0);
    while i < b.len() {
        let len = b[i..].iter().take_while(|c| word(c)).count();
        if len == 0 { i += 1; continue }
        let starts = if i == 0 { anchored } else { b[i - 1] != b'*' };
        let ends = b.get(i + len).is_some_and(|c| *c != b'*');
        if starts && ends && len > 1 && best.is_none_or(|x| x.len() < len) { best = Some(&b[i..i + len]) }
        i += len;
    }
    best.map(word_hash)
}

impl Engine {
    #[allow(dead_code)]
    pub fn new(f: Filters) -> Engine {
        let pages = Pages::new(&f, true);
        let mut e = Engine { hosts: f.hosts.into_iter().collect(), nets: f.nets, pages, ..Default::default() };
        for (i, n) in e.nets.iter().enumerate() {
            let i = i as u32;
            match &n.pattern {
                Pattern::Host(h) => e.by_host.entry(h.clone()).or_default().push(i),
                Pattern::Text(p) if best_word(p).is_some() => e.by_word.entry(best_word(p).unwrap_or(0)).or_default().push(i),
                _ if !n.sites.yes.is_empty() => n.sites.yes.iter().for_each(|s| e.by_site.entry(s.clone()).or_default().push(i)),
                _ => e.rest.push(i),
            }
        }
        e
    }

    /// Whether to load something.
    pub fn decide(&self, r: &Request) -> Decision {
        if !["http", "ws"].iter().any(|s| r.url.get(..s.len()).is_some_and(|u| u.eq_ignore_ascii_case(s))) {
            return Decision::Allow;
        }
        let lower = r.url.to_ascii_lowercase();
        let host = host_of(&lower);
        let from = host_of(r.from).to_ascii_lowercase();
        let third = base_domain(host) != base_domain(&from);
        let hosts: Vec<&str> = std::iter::once(host).chain(host.match_indices('.').map(|(i, _)| &host[i + 1..])).collect();
        let mut near: Vec<u32> = self.rest.clone();
        for h in &hosts { near.extend(self.by_host.get(*h).into_iter().flatten()) }
        for w in lower.as_bytes().split(|c| !c.is_ascii_alphanumeric()).filter(|w| w.len() > 1) { near.extend(self.by_word.get(&word_hash(w)).into_iter().flatten()) }
        for s in names_for(&from) { near.extend(self.by_site.get(&s).into_iter().flatten()) }
        near.sort_unstable();
        near.dedup();
        let fits = |n: &Net| {
            n.kinds & r.kind.bit() != 0
                && n.third_party.is_none_or(|t| t == third)
                && match &n.pattern {
                    Pattern::Host(_) => true,
                    Pattern::Text(p) => pattern_fits(p, if n.match_case { r.url } else { &lower }),
                    Pattern::Regex(x) => x.is_match(if n.match_case { r.url } else { &lower }),
                }
                && n.sites.covers(&from)
                && n.to.covers(host)
        };
        let hits: Vec<&Net> = near.iter().map(|i| &self.nets[*i as usize]).filter(|n| fits(n)).collect();
        // The page itself allowed with $document: nothing on it is blocked.
        let usual = USUAL_KINDS & r.kind.bit() != 0;
        let blocked = hits.iter().any(|n| !n.exception && !n.redirect_only) || usual && hosts.iter().any(|h| self.hosts.contains(*h));
        let important = hits.iter().any(|n| n.important && !n.exception && !n.redirect_only);
        if !blocked || hits.iter().any(|n| n.exception && (n.important || !important)) || usual && r.page != r.url && self.page_allowed(r.page) {
            return Decision::Allow;
        }
        match hits.iter().filter(|n| !n.exception).find_map(|n| n.redirect.as_deref().and_then(stand_in)) {
            Some(s) => Decision::Redirect(s),
            None => Decision::Block,
        }
    }

    /// "@@||site^$document": the whole page is left alone.
    fn page_allowed(&self, page: &str) -> bool {
        let lower = page.to_ascii_lowercase();
        let host = host_of(&lower);
        std::iter::once(host).chain(host.match_indices('.').map(|(i, _)| &host[i + 1..])).any(|h| {
            self.by_host.get(h).into_iter().flatten().any(|i| {
                let n = &self.nets[*i as usize];
                n.exception && n.kinds & Kind::Document.bit() != 0 && n.sites.covers(host)
            })
        })
    }
}

/// Harmless answers for the resource names lists redirect to. None: plain blocking does.
fn stand_in(name: &str) -> Option<Stand> {
    const GIF: &[u8] = b"GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\x00\x00\x00!\xf9\x04\x01\x00\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;";
    let name = name.split(':').next().unwrap_or("").trim_start_matches("abp-resource");
    Some(match name {
        "noopjs" | "noop.js" | "blank-js" | "noop-0.1s.js" => Stand { mime: "text/javascript", body: b"(function(){})();" },
        "nooptext" | "noop.txt" | "blank-text" | "empty" | "none" => Stand { mime: "text/plain", body: b"" },
        "noopcss" | "noop.css" | "blank-css" => Stand { mime: "text/css", body: b"" },
        "noopjson" | "noop.json" => Stand { mime: "application/json", body: b"{}" },
        "noopframe" | "noop.html" | "blank-html" => Stand { mime: "text/html", body: b"<!DOCTYPE html><title></title>" },
        "1x1.gif" | "2x2.png" | "32x32.png" | "3x2.png" | "1x1-transparent-gif" | "2x2-transparent-png" => Stand { mime: "image/gif", body: GIF },
        _ => return None,
    })
}

/// What pages get besides blocked requests: hiding rules and scriptlets.
#[derive(Default, Debug, Serialize, Deserialize)]
pub struct Pages {
    items: Vec<Cosmetic>,
    by_site: HashMap<String, Vec<u32>>,
    /// Hiding selectors for every site (only for engines that can't take them as rules).
    generic: Vec<String>,
    #[serde(skip)]
    no_hide: Vec<NoHide>,
}

/// What to add to one page.
#[derive(Default, Debug, PartialEq)]
pub struct PageFilters {
    /// A style sheet to add.
    pub css: String,
    /// Hiding rules in steps: [[steps, action, argument], …].
    pub steps: Vec<(Vec<Step>, String, String)>,
    /// Scriptlets: (name, arguments).
    pub scripts: Vec<(String, Vec<String>)>,
}

impl PageFilters {
    pub fn is_empty(&self) -> bool {
        self.css.is_empty() && self.steps.is_empty() && self.scripts.is_empty()
    }
}

impl Pages {
    /// `everything`: also the plain hiding rules, for an engine without rules of its own. Otherwise only what
    /// `webkit_can_hide` leaves over.
    pub fn new(f: &Filters, everything: bool) -> Pages {
        let mut p = Pages::default();
        let excepted: HashSet<&Extra> = f.cosmetics.iter().filter(|c| c.exception && c.sites.everywhere()).map(|c| &c.extra).collect();
        let exceptions = sites_excepted(f);
        for c in &f.cosmetics {
            if excepted.contains(&c.extra) { continue }
            if let (Extra::Hide(s), false) = (&c.extra, c.exception) {
                if c.sites.everywhere() {
                    if everything { p.generic.push(s.clone()) }
                    continue;
                }
                if !everything && webkit_can_hide(c, &exceptions) { continue }
            }
            // Something for "everywhere but these" would need our script on every page.
            if c.sites.yes.is_empty() { continue }
            let i = p.items.len() as u32;
            // An exception to a plain hiding rule only matters if the rule itself is here.
            if c.exception && !everything && matches!(c.extra, Extra::Hide(_)) && !exceptions.contains_key(&c.extra) { continue }
            c.sites.yes.iter().for_each(|s| p.by_site.entry(s.clone()).or_default().push(i));
            p.items.push(c.clone());
        }
        if everything { p.no_hide.clone_from(&f.no_hide) }
        p
    }

    /// What this page gets, by its own address (each iframe has its own).
    pub fn page(&self, url: &str) -> PageFilters {
        let lower = url.to_ascii_lowercase();
        let host = host_of(&lower);
        let mut out = PageFilters::default();
        if host.is_empty() { return out }
        let mut ids: Vec<u32> = names_for(host).filter_map(|n| self.by_site.get(&n)).flatten().copied().collect();
        ids.sort_unstable();
        ids.dedup();
        let here: Vec<&Cosmetic> = ids.iter().map(|i| &self.items[*i as usize]).filter(|c| c.sites.covers(host)).collect();
        let not: HashSet<&Extra> = here.iter().filter(|c| c.exception).map(|c| &c.extra).collect();
        let no_scripts = not.contains(&Extra::Script(String::new(), vec![]));
        let off = |generic: bool| self.no_hide.iter().any(|n| (if generic { n.generic } else { n.specific }) && match &n.net.pattern {
            Pattern::Host(h) => site_matches(h, host),
            Pattern::Text(p) => pattern_fits(p, &lower),
            Pattern::Regex(x) => x.is_match(&lower),
        } && n.net.sites.covers(host));
        let mut hide: Vec<&str> = Vec::new();
        if !self.generic.is_empty() && !off(true) {
            hide.extend(self.generic.iter().filter(|s| not.is_empty() || !not.contains(&Extra::Hide((*s).clone()))).map(String::as_str));
        }
        let no_specific = !self.no_hide.is_empty() && off(false);
        for c in here.iter().filter(|c| !c.exception && !not.contains(&c.extra)) {
            match &c.extra {
                Extra::Script(name, args) if !no_scripts && !out.scripts.iter().any(|s| s.0 == *name && s.1 == *args) => out.scripts.push((name.clone(), args.clone())),
                Extra::Script(..) => {}
                _ if no_specific => {}
                Extra::Hide(s) => hide.push(s),
                Extra::Style(s, css) => out.css.push_str(&format!("{s}{{{css}}}\n")),
                Extra::Steps(steps, act, arg) => out.steps.push((steps.clone(), act.clone(), arg.clone())),
            }
        }
        // In small groups: a selector that an engine can't read takes only its own group with it.
        for group in hide.chunks(20) {
            out.css.push_str(&format!("{}{{display:none!important}}\n", group.join(",")));
        }
        out
    }
}

/// Sites where a hiding rule is switched off by "site#@#rule".
pub fn sites_excepted(f: &Filters) -> HashMap<&Extra, Vec<&str>> {
    let mut out: HashMap<&Extra, Vec<&str>> = HashMap::new();
    for c in f.cosmetics.iter().filter(|c| c.exception && matches!(c.extra, Extra::Hide(_))) {
        out.entry(&c.extra).or_default().extend(c.sites.yes.iter().map(String::as_str));
    }
    out
}

/// Whether WebKit's own hiding rules can say this exactly: named hosts only, or every site but some, and no exceptions.
pub fn webkit_can_hide(c: &Cosmetic, exceptions: &HashMap<&Extra, Vec<&str>>) -> bool {
    matches!(c.extra, Extra::Hide(_))
        && !c.exception
        && (c.sites.yes.is_empty() || c.sites.no.is_empty())
        && !c.sites.yes.iter().chain(&c.sites.no).any(|s| s.ends_with(".*"))
        && (c.sites.yes.is_empty() || !exceptions.contains_key(&c.extra))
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

    fn ask(e: &Engine, url: &str, page: &str, kind: Kind) -> Decision {
        e.decide(&Request { url, page, from: page, kind })
    }

    #[test]
    fn parses_hosts_and_plain_lists() {
        let t = "# c\n0.0.0.0 ads.example.com\n127.0.0.1 localhost\n0.0.0.0 0.0.0.0\ntracker.net # x\n10.0.0.1 lan.host\n";
        assert_eq!(parse_hosts(t), vec!["ads.example.com", "tracker.net"]);
        assert!(!is_adblock("0.0.0.0 ads.example.com\n") && is_adblock("! x\n||a.com^\n"));
    }

    #[test]
    fn names_and_owners_of_hosts() {
        assert_eq!((base_domain("ads.bbc.co.uk"), base_domain("a.b.example.com"), base_domain("localhost"), base_domain("10.0.0.1")), ("bbc.co.uk", "example.com", "localhost", "10.0.0.1"));
        assert_eq!((host_of("https://me@A.com:80/x"), host_of("about:blank"), host_of("https://a.com?x=https://b.com/")), ("A.com", "", "a.com"));
        assert!(site_matches("google.*", "www.google.co.uk") && site_matches("google.*", "google.com") && !site_matches("google.*", "google.evil.com") && !site_matches("oogle.*", "google.com"));
        assert!(site_matches("a.com", "x.a.com") && !site_matches("a.com", "ba.com"));
        let s = Sites::parse("a.com,~news.a.com", ',').unwrap();
        assert!(s.covers("www.a.com") && !s.covers("x.news.a.com") && !s.covers("b.com"));
        assert!(Sites::parse("~a.com", ',').unwrap().covers("b.com"));
        assert_eq!(Sites::parse("/x/", '|'), None);
    }

    #[test]
    fn patterns_fit_like_adblocks() {
        for (p, url, fits) in [
            ("||ads.com^", "https://x.ads.com/a", true), ("||ads.com^", "https://bads.com/a", false), ("||ads.com^", "https://ads.com.evil.net/", false), ("||ads.com/x", "https://a.net/?u=ads.com/x", false),
            ("/banner/*/img", "https://a.com/banner/1/2/img.png", true), ("|https://a.", "https://a.com/", true), ("|a.", "https://a.com/", false), ("swf|", "https://a.com/x.swf", true),
            ("swf|", "https://a.com/x.swf?1", false), ("-ad^", "https://a.com/x-ad", true), ("-ad^", "https://a.com/x-ad1", false), ("^ad=1^", "https://a.com/?ad=1&x", true), ("a*b*c|", "abxbcc", true),
            ("||a.com^*/x^", "https://a.com/y/x", true), ("*", "https://a.com/", true),
        ] {
            assert_eq!(pattern_fits(p, url), fits, "{p} {url}");
        }
    }

    #[test]
    fn requests() {
        let e = Engine::new(read("||ads.com^\n@@||ads.com/ok/$script\n||must.com^$important\n@@||must.com^\n||t.net^$3p\n/track.js?$script,domain=a.com|~b.a.com\n||cdn.com/gpt.js$script,redirect=noop.js\n\
            *$script,3p,denyallow=good.net,domain=c.com\n||site.org/BadCase$match-case\n||bad.org^$doc\n@@||calm.org^$document\n/^https:\\/\\/r[0-9]+\\.net\\//$xhr\n||soft.com^\n||soft.com^$script,redirect-rule=noopjs\n"));
        let a = "https://a.com/";
        for (url, page, kind, want) in [
            ("https://x.ads.com/1", a, Kind::Image, Decision::Block), ("https://ads.com/ok/1", a, Kind::Script, Decision::Allow), ("https://ads.com/ok/1", a, Kind::Image, Decision::Block),
            ("https://ads.com/", "", Kind::Document, Decision::Allow), ("https://must.com/", a, Kind::Xhr, Decision::Block), ("https://t.net/x", "https://www.t.net/", Kind::Image, Decision::Allow),
            ("https://t.net/x", a, Kind::Image, Decision::Block), ("https://z.com/track.js?1", "https://www.a.com/", Kind::Script, Decision::Block), ("https://z.com/track.js?1", "https://b.a.com/", Kind::Script, Decision::Allow),
            ("https://z.com/track.js?1", "https://z.com/", Kind::Script, Decision::Allow), ("https://q.com/x.js", "https://c.com/", Kind::Script, Decision::Block), ("https://cdn.good.net/x.js", "https://c.com/", Kind::Script, Decision::Allow),
            ("https://site.org/BadCase", a, Kind::Image, Decision::Block), ("https://site.org/badcase", a, Kind::Image, Decision::Allow), ("https://bad.org/", "", Kind::Document, Decision::Block),
            ("https://ads.com/x", "https://calm.org/y", Kind::Image, Decision::Allow), ("https://r12.net/x", a, Kind::Xhr, Decision::Block), ("https://r12.net/x", a, Kind::Image, Decision::Allow),
            ("data:text/plain,ads.com", a, Kind::Image, Decision::Allow),
        ] {
            assert_eq!(ask(&e, url, page, kind), want, "{url} on {page} as {kind:?}");
        }
        assert!(matches!(ask(&e, "https://cdn.com/gpt.js", a, Kind::Script), Decision::Redirect(s) if s.mime == "text/javascript"));
        assert!(matches!(ask(&e, "https://soft.com/x.js", a, Kind::Script), Decision::Redirect(_)));
        assert_eq!(ask(&e, "https://soft.com/x.png", a, Kind::Image), Decision::Block);
    }

    #[test]
    fn conditions_and_comments() {
        let f = read("!#if env_firefox\n||no.com^\n!#else\n||yes.com^\n!#endif\n!#if !ext_ubol && ext_ublock\n||also.com^\n!#endif\n! ||comment.com^\n");
        assert_eq!(f.hosts, ["also.com", "yes.com"]);
    }

    #[test]
    fn hiding_by_steps() {
        let extra = |s: &str| read(s).cosmetics.pop().map(|c| c.extra);
        assert_eq!(extra("a.com##.x"), Some(Extra::Hide(".x".into())));
        assert_eq!(extra("a.com##.x:style(top: 0 !important)"), Some(Extra::Style(".x".into(), "top: 0 !important".into())));
        assert_eq!(extra("a.com##li:has-text(/Ad (1|2)/i):upward(2)"), Some(Extra::Steps(vec![Step::Css("li".into()), Step::Do("has-text".into(), "/Ad (1|2)/i".into()), Step::Do("upward".into(), "2".into())], "hide".into(), "".into())));
        assert_eq!(extra("a.com#?#div:has(> span:-abp-contains(Ad)) .y"), Some(Extra::Steps(vec![Step::Css("div".into()), Step::Inside(true, vec![Step::Css("> span".into()), Step::Do("has-text".into(), "Ad".into())]), Step::Css(".y".into())], "hide".into(), "".into())));
        assert_eq!(extra("a.com##.x:remove()"), Some(Extra::Steps(vec![Step::Css(".x".into())], "remove".into(), "".into())));
        for no in ["a.com##^script", "a.com##.x:-abp-properties(a)", "a.com##.x{}", "a.com##:matches-media(x)", "a.com##+js(nothing-like-it)", "a.com#$#hide", "a.com##div:unknown(x)", "a.com##.1x", "a.com##a[b"] {
            assert_eq!(extra(no), None, "{no}");
        }
        for css in ["a[href^=\"https://x/?a=b:c(\"]", "div:not(.a, .b:first-child) > p", "#a\\:b", "DIV[id*='ad' i]", ".x::before", "a:nth-child(2n + 1)"] {
            assert!(plain_css(css), "{css}");
        }
    }

    #[test]
    fn scriptlets_and_their_exceptions() {
        assert_eq!(split_args(r#"a, b\,c, '{"x", 1}', /a\,b/"#), ["a", "b,c", r#"{"x", 1}"#, "/a,b/"]);
        let p = Pages::new(&read("a.com##+js(aopr, x.y)\na.com##+js(set, z, true)\nb.a.com#@#+js(aopr, x.y)\nquiet.a.com#@#+js()\nshop.*##+js(nostif, ad)\n"), false);
        assert_eq!(p.page("https://a.com/").scripts, [("abort-on-property-read".to_string(), vec!["x.y".to_string()]), ("set-constant".into(), vec!["z".into(), "true".into()])]);
        assert_eq!(p.page("https://b.a.com/").scripts.len(), 1);
        assert!(p.page("https://quiet.a.com/").is_empty() && p.page("https://other.com/").is_empty());
        assert_eq!(p.page("https://shop.de/").scripts.len(), 1);
    }

    #[test]
    fn everything_for_an_engine_without_rules() {
        let e = Engine::new(read("##.ad\n##.promo\nshop.com#@#.promo\nshop.com##.own\n@@||plain.org^$ghide\nplain.org##.own\n"));
        assert_eq!(e.pages.page("https://shop.com/").css, ".ad,.own{display:none!important}\n");
        assert_eq!(e.pages.page("https://plain.org/").css, ".own{display:none!important}\n");
        assert_eq!(e.pages.page("https://x.org/").css, ".ad,.promo{display:none!important}\n");
    }
}
