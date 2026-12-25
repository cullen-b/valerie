use crate::config::Route;

/// `*` matches any run of characters; matching is case-insensitive.
pub fn glob(pattern: &str, text: &str) -> bool {
    let p: Vec<char> = pattern.to_lowercase().chars().collect();
    let t: Vec<char> = text.to_lowercase().chars().collect();
    let (mut pi, mut ti, mut star, mut mark) = (0, 0, None, 0);
    while ti < t.len() {
        if pi < p.len() && p[pi] == '*' {
            star = Some(pi);
            mark = ti;
            pi += 1;
        } else if pi < p.len() && p[pi] == t[ti] {
            pi += 1;
            ti += 1;
        } else if let Some(s) = star {
            pi = s + 1;
            mark += 1;
            ti = mark;
        } else {
            return false;
        }
    }
    p[pi..].iter().all(|c| *c == '*')
}

/// What each `*` in `pattern` matched in `text` (None if it doesn't match). Lazy: each * takes as little as it can.
pub fn captures(pattern: &str, text: &str) -> Option<Vec<String>> {
    fn go(p: &[char], t: &[char], out: &mut Vec<String>) -> bool {
        match p.first() {
            None => t.is_empty(),
            Some('*') => (0..=t.len()).any(|n| {
                out.push(t[..n].iter().collect());
                if go(&p[1..], &t[n..], out) {
                    return true;
                }
                out.pop();
                false
            }),
            Some(c) => t.first().is_some_and(|x| x.to_lowercase().eq(c.to_lowercase())) && go(&p[1..], &t[1..], out),
        }
    }
    let (p, t): (Vec<char>, Vec<char>) = (pattern.chars().collect(), text.chars().collect());
    if p.iter().filter(|c| **c == '*').count() > 8 {
        return None; // keep the search small
    }
    let mut out = Vec::new();
    go(&p, &t, &mut out).then_some(out)
}

/// The address a `redirect` rule sends `url` to, if one matches (a rule whose result would match it again is skipped).
pub fn redirect(rules: &[crate::config::NetRule], url: &str) -> Option<String> {
    for r in rules.iter().filter(|r| !r.redirect.trim().is_empty() && !r.to.trim().is_empty()) {
        if !r.site.trim().is_empty() && !crate::plugins::matches(&[r.site.trim().to_string()], url) {
            continue;
        }
        let Some(caps) = captures(r.redirect.trim(), url) else { continue };
        let mut out = String::new();
        let mut caps = caps.into_iter();
        for c in r.to.trim().chars() {
            if c == '*' {
                out.push_str(&caps.next().unwrap_or_default());
            } else {
                out.push(c);
            }
        }
        if out != url && captures(r.redirect.trim(), &out).is_none() && (out.starts_with("http://") || out.starts_with("https://")) {
            return Some(out);
        }
    }
    None
}

/// Headers from `header` rules for pages at this address ("Name: value").
pub fn headers(rules: &[crate::config::NetRule], url: &str) -> Vec<(String, String)> {
    rules
        .iter()
        .filter(|r| !r.header.trim().is_empty() && (r.site.trim().is_empty() || crate::plugins::matches(&[r.site.trim().to_string()], url)))
        .filter_map(|r| r.header.split_once(':').map(|(n, v)| (n.trim().to_string(), v.trim().to_string())))
        .filter(|(n, _)| !n.is_empty() && n.chars().all(|c| c.is_ascii_alphanumeric() || c == '-'))
        .collect()
}

/// Air Traffic Control: the space a URL should open in, if any rule matches.
pub fn route<'a>(routes: &'a [Route], url: &str) -> Option<&'a str> {
    let host = url::Url::parse(url).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_default();
    routes
        .iter()
        .find(|r| {
            if r.pattern.contains("://") {
                glob(&r.pattern, url)
            } else {
                glob(&r.pattern, &host) || glob(&format!("*.{}", r.pattern), &host)
            }
        })
        .map(|r| r.space.as_str())
}

/// Turn command-bar input into a URL: real URLs pass through, bare domains get https, everything else is a search.
pub fn resolve_input(input: &str, search_engine: &str) -> String {
    let s = input.trim();
    let has_scheme = ["http://", "https://", "file://", "about:", "data:", "view-source:", "webkit-extension://", "chrome-extension://"]
        .iter()
        .any(|p| s.to_lowercase().starts_with(p));
    if has_scheme {
        return s.to_string();
    }
    let host = s.split('/').next().unwrap_or("");
    let is_ip = host.parse::<std::net::SocketAddr>().is_ok()
        || host.parse::<std::net::Ipv4Addr>().is_ok()
        || host.strip_prefix('[').and_then(|h| h.strip_suffix(']')).is_some_and(|h| h.parse::<std::net::Ipv6Addr>().is_ok());
    let looks_like_host = !s.contains(' ')
        && (s.starts_with("localhost")
            || is_ip
            || s.split('/').next().is_some_and(|h| {
                let h = h.split(':').next().unwrap_or(h);
                h.contains('.') && !h.starts_with('.') && !h.ends_with('.')
                    && h.rsplit('.').next().is_some_and(|tld| tld.chars().all(|c| c.is_ascii_alphanumeric()) && tld.len() >= 2)
            }));
    // One word is a computer on your own network when a slash or a port comes right after it: nas/, printer:8080/jobs.
    // (Not go/x: "and/or" and "he/him" are searches.)
    let word = |w: &str| w.starts_with(|c: char| c.is_ascii_alphabetic()) && w.chars().all(|c| c.is_ascii_alphanumeric() || c == '-');
    let own_network = !s.contains(' ')
        && match host.split_once(':') {
            Some((w, port)) => word(w) && port.len() >= 2 && port.parse::<u16>().is_ok(),
            None => word(host) && s.strip_prefix(host) == Some("/"),
        };
    if looks_like_host || own_network {
        // Names only a home or office network knows: those servers seldom have a certificate.
        let name = host.split(':').next().unwrap_or(host).to_ascii_lowercase();
        let local = [".lan", ".local", ".home.arpa", ".internal", ".localhost"].iter().any(|end| name.ends_with(end));
        let scheme = if s.starts_with("localhost") || is_ip || own_network || local { "http" } else { "https" };
        return format!("{scheme}://{s}");
    }
    let q: String = url::form_urlencoded::byte_serialize(s.as_bytes()).collect();
    search_engine.replace("%s", &q)
}

/// The `remember_account` entry an address falls under, and its site (the host without "www.").
pub fn account_site<'a>(sites: &'a [crate::config::AccountSite], url: &str) -> Option<(&'a crate::config::AccountSite, String)> {
    let u = url::Url::parse(url).ok().filter(|u| matches!(u.scheme(), "http" | "https"))?;
    let host = u.host_str()?.trim_start_matches("www.").to_ascii_lowercase();
    let r = sites.iter().find(|r| !r.pattern.trim().is_empty() && crate::plugins::matches(&[r.pattern.trim().to_string()], url))?;
    (r.skip.is_empty() || !crate::plugins::matches(&r.skip, url)).then_some((r, host))
}

/// The account an address names, with its site: ("youtube.com", "1") from `youtube.com/?authuser=1`,
/// ("mail.google.com", "1") from `mail.google.com/mail/u/1/` (path: u).
pub fn account_in(sites: &[crate::config::AccountSite], url: &str) -> Option<(String, String)> {
    let (r, site) = account_site(sites, url)?;
    let u = url::Url::parse(url).ok()?;
    let from_query = u.query_pairs().find(|(k, _)| !r.query.is_empty() && *k == r.query.as_str()).map(|(_, v)| v.into_owned());
    let path = r.path.trim_matches('/');
    let from_path = (!path.is_empty()).then(|| u.path_segments().and_then(|mut s| s.by_ref().skip_while(|x| *x != path).nth(1).map(str::to_string))).flatten();
    let account = from_query.or(from_path)?;
    let ok = !account.is_empty() && account.len() <= 100 && account.chars().all(|c| c.is_ascii_alphanumeric() || "@.+_-".contains(c));
    ok.then_some((site, account))
}

/// The site and the address part to add, when an address falls under `remember_account` but names no account yet.
pub fn site_without_account<'a>(sites: &'a [crate::config::AccountSite], url: &str) -> Option<(String, &'a str)> {
    let (r, site) = account_site(sites, url)?;
    (account_in(sites, url).is_none() && !r.query.trim().is_empty()).then(|| (site, r.query.trim()))
}

/// `url` with `query=account` added to its query.
pub fn with_account(url: &str, query: &str, account: &str) -> String {
    let Ok(mut u) = url::Url::parse(url) else { return url.to_string() };
    u.query_pairs_mut().append_pair(query, account);
    u.to_string()
}

/// Whether a new window must stay linked to the page that opened it: a blank one the page fills in itself, or an OAuth,
/// OpenID or SAML sign-in, which reports back to it.
pub fn needs_its_opener(url: &str) -> bool {
    if matches!(url, "" | "about:blank") {
        return true;
    }
    let Ok(u) = url::Url::parse(url) else { return false };
    let has = |k: &str| u.query_pairs().any(|(n, _)| n.eq_ignore_ascii_case(k));
    matches!(u.scheme(), "http" | "https") && (has("SAMLRequest") || (has("client_id") && (has("redirect_uri") || has("response_type"))))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sign_ins_and_blank_windows_need_their_opener() {
        for url in ["", "about:blank", "https://github.com/login/oauth/authorize?client_id=a&redirect_uri=b",
            "https://login.example.com/authorize?response_type=code&client_id=a", "https://idp.example.com/sso?SAMLRequest=x"] {
            assert!(needs_its_opener(url), "{url}");
        }
        for url in ["https://example.com/", "https://example.com/login", "https://example.com/?client_id=a", "about:srcdoc", "mailto:a@b.c?client_id=1&redirect_uri=2"] {
            assert!(!needs_its_opener(url), "{url}");
        }
    }

    #[test]
    fn accounts_in_addresses() {
        use crate::config::AccountSite;
        let site = |m: &str, q: &str, p: &str, skip: &[&str]| AccountSite { pattern: m.into(), query: q.into(), path: p.into(), skip: skip.iter().map(|s| s.to_string()).collect() };
        let sites = vec![site("google.com", "authuser", "u", &["accounts.google.com"]), site("youtube.com", "authuser", "", &["music.youtube.com"]), site("dropbox.com", "role", "", &[])];
        let has = |u: &str| account_in(&sites, u);
        assert_eq!(has("https://www.youtube.com/?authuser=1"), Some(("youtube.com".into(), "1".into())));
        assert_eq!(has("https://mail.google.com/mail/u/2/#inbox"), Some(("mail.google.com".into(), "2".into())));
        assert_eq!(has("https://www.youtube.com/signin?action_handle_signin=true&authuser=0&next=%2F"), Some(("youtube.com".into(), "0".into())));
        assert_eq!(has("https://www.dropbox.com/home?role=work"), Some(("dropbox.com".into(), "work".into())));
        assert_eq!(has("https://www.youtube.com/u/3"), None); // YouTube's entry has no path
        assert_eq!(has("https://accounts.google.com/x?authuser=1"), None);
        assert_eq!(has("https://example.com/?authuser=1"), None);
        assert_eq!(has("https://www.youtube.com/watch?v=abc"), None);
        assert_eq!(site_without_account(&sites, "https://www.youtube.com/watch?v=abc"), Some(("youtube.com".into(), "authuser")));
        assert_eq!(site_without_account(&sites, "https://mail.google.com/mail/u/0/"), None);
        assert_eq!(site_without_account(&sites, "https://music.youtube.com/"), None);
        assert_eq!(site_without_account(&[], "https://www.youtube.com/"), None);
        assert_eq!(with_account("https://www.youtube.com/watch?v=abc", "authuser", "1"), "https://www.youtube.com/watch?v=abc&authuser=1");
        assert_eq!(with_account("https://mail.google.com/mail/#inbox", "authuser", "1"), "https://mail.google.com/mail/?authuser=1#inbox");
    }

    #[test]
    fn globbing() {
        assert!(glob("*.edu", "canvas.mit.edu"));
        assert!(!glob("*.edu", "education.com"));
        assert!(glob("https://docs.google.com/*", "https://docs.google.com/doc/1"));
    }

    #[test]
    fn routes_match_host_and_subdomains() {
        let r = vec![
            Route { pattern: "*.edu".into(), space: "School".into() },
            Route { pattern: "github.com".into(), space: "Work".into() },
        ];
        assert_eq!(route(&r, "https://www.stanford.edu/x"), Some("School"));
        assert_eq!(route(&r, "https://gist.github.com/"), Some("Work"));
        assert_eq!(route(&r, "https://example.com"), None);
    }

    #[test]
    fn input_resolution() {
        let se = "https://s/?q=%s";
        assert_eq!(resolve_input("example.com", se), "https://example.com");
        assert_eq!(resolve_input("localhost:3000", se), "http://localhost:3000");
        for (typed, opens) in [("nas/", "http://nas/"), ("printer:8080/jobs", "http://printer:8080/jobs"), ("host.lan:8080", "http://host.lan:8080"), ("pi.local", "http://pi.local"), ("example.com:8443/a", "https://example.com:8443/a")] {
            assert_eq!(resolve_input(typed, se), opens);
        }
        for search in ["and/or", "he/him", "3:16", "note:", "24/7", "w/o", "what is nas/"] {
            assert!(resolve_input(search, se).starts_with(se.split("%s").next().unwrap()), "{search}");
        }
        assert_eq!(resolve_input("rust borrow checker", se), "https://s/?q=rust+borrow+checker");
        assert_eq!(resolve_input("v1.2", se), "https://s/?q=v1.2");
        assert_eq!(resolve_input("127.0.0.1:8960/p", se), "http://127.0.0.1:8960/p");
        assert_eq!(resolve_input("192.168.1.1", se), "http://192.168.1.1");
        assert_eq!(resolve_input("[::1]:8960/p", se), "http://[::1]:8960/p");
        assert_eq!(resolve_input("3.5 kg", se), "https://s/?q=3.5+kg");
        assert_eq!(resolve_input("webkit-extension://ABC/popup.html", se), "webkit-extension://ABC/popup.html");
    }
}

/// Remove tracking parameters (`utm_*`, `fbclid`, …) from a URL's query. Returns the URL unchanged when none match.
pub fn strip_tracking(url: &str, params: &[String]) -> String {
    let Ok(mut u) = url::Url::parse(url) else { return url.to_string() };
    if u.query().is_none() || params.is_empty() {
        return url.to_string();
    }
    let hit = |k: &str| params.iter().any(|p| p.strip_suffix('*').map_or(p.eq_ignore_ascii_case(k), |pre| k.to_ascii_lowercase().starts_with(&pre.to_ascii_lowercase())));
    let query = u.query().unwrap_or_default().to_string();
    // What stays is left exactly as it was: some sites sign their addresses.
    let tracks = |pair: &str| url::form_urlencoded::parse(pair.as_bytes()).next().is_some_and(|(k, _)| hit(&k));
    let keep: Vec<&str> = query.split('&').filter(|p| !tracks(p)).collect();
    if keep.len() == query.split('&').count() {
        return url.to_string();
    }
    u.set_query((!keep.is_empty()).then(|| keep.join("&")).as_deref());
    u.to_string()
}

/// How well an open page answers a link from another app (`links.switch_to_open_tab`): 2 = the same address, 1 = another page
/// of the local site whose front page the link names, because dev servers open that one each time they start.
pub fn shows_already(setting: &str, link: &str, open: &str) -> Option<u8> {
    let local = crate::projects::is_local(link);
    if !(setting == "any_site" || setting == "localhost" && local) {
        return None;
    }
    let (link, open) = (url::Url::parse(link).ok()?, url::Url::parse(open).ok()?);
    let page = |u: &url::Url| (u.origin().ascii_serialization(), u.path().trim_end_matches('/').to_string(), u.query().map(str::to_string));
    if link.scheme().starts_with("http") && page(&link) == page(&open) && (link.fragment().is_none() || link.fragment() == open.fragment()) {
        return Some(2);
    }
    let front = link.path() == "/" && link.query().is_none() && link.fragment().is_none();
    (local && front && link.origin() == open.origin()).then_some(1)
}

#[cfg(test)]
mod open_already_tests {
    use super::shows_already;

    #[test]
    fn a_link_finds_the_page_that_is_open() {
        let local = |link, open| shows_already("localhost", link, open);
        assert_eq!(local("http://localhost:3000", "http://localhost:3000/"), Some(2));
        assert_eq!(local("http://localhost:3000/", "http://localhost:3000/dashboard?tab=2"), Some(1));
        assert_eq!(local("http://localhost:3000/docs", "http://localhost:3000/dashboard"), None);
        assert_eq!(local("http://localhost:3000/?token=abc", "http://localhost:3000/"), None, "a sign-in link has to load");
        assert_eq!(local("http://localhost:3000/a#b", "http://localhost:3000/a"), None);
        assert_eq!(local("http://localhost:3000/", "http://localhost:3001/"), None);
        assert_eq!(local("https://github.com/a/b", "https://github.com/a/b"), None);
        assert_eq!(shows_already("any_site", "https://github.com/a/b", "https://github.com/a/b/"), Some(2));
        assert_eq!(shows_already("any_site", "https://github.com/", "https://github.com/a/b"), None);
        assert_eq!(shows_already("off", "http://localhost:3000/", "http://localhost:3000/"), None);
    }
}

#[cfg(test)]
mod tracking_tests {
    #[test]
    fn strips_only_tracking_params() {
        let p = vec!["utm_*".to_string(), "fbclid".to_string()];
        assert_eq!(super::strip_tracking("https://a.com/x?utm_source=t&id=3&fbclid=9", &p), "https://a.com/x?id=3");
        assert_eq!(super::strip_tracking("https://a.com/x?utm_medium=e", &p), "https://a.com/x");
        assert_eq!(super::strip_tracking("https://a.com/x?q=a+b&page=2", &p), "https://a.com/x?q=a+b&page=2");
        assert_eq!(super::strip_tracking("https://a.com/x?a&utm_source=t&b=c%20d", &p), "https://a.com/x?a&b=c%20d");
    }
}

#[cfg(test)]
mod rule_tests {
    use crate::config::NetRule;

    #[test]
    fn redirects_fill_in_what_the_stars_matched() {
        let rules = [NetRule { redirect: "https://www.reddit.com/*".into(), to: "https://old.reddit.com/*".into(), ..Default::default() },
                     NetRule { redirect: "*://*.loop.com/*".into(), to: "https://a.loop.com/*".into(), ..Default::default() }];
        assert_eq!(super::redirect(&rules, "https://www.reddit.com/r/rust?x=1").as_deref(), Some("https://old.reddit.com/r/rust?x=1"));
        assert_eq!(super::redirect(&rules, "https://old.reddit.com/r/rust"), None);
        assert_eq!(super::redirect(&rules, "https://b.loop.com/x"), None, "a result that matches again would loop");
        let h = [NetRule { header: "DNT: 1".into(), ..Default::default() }, NetRule { header: "X-Only: yes".into(), site: "a.com".into(), ..Default::default() }];
        assert_eq!(super::headers(&h, "https://b.com/"), vec![("DNT".to_string(), "1".to_string())]);
        assert_eq!(super::headers(&h, "https://www.a.com/").len(), 2);
    }
}
