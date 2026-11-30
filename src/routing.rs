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
    let has_scheme = ["http://", "https://", "file://", "about:", "data:", "view-source:", "webkit-extension://"]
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
    if looks_like_host {
        let scheme = if s.starts_with("localhost") || is_ip { "http" } else { "https" };
        return format!("{scheme}://{s}");
    }
    let q: String = url::form_urlencoded::byte_serialize(s.as_bytes()).collect();
    search_engine.replace("%s", &q)
}

/// The Google site an address is on, when that site picks its account from the address (`authuser=N` or `/u/N/`):
/// the host without "www.". Sign-in pages and YouTube Music (which ignores the address) are left out.
pub fn google_site(url: &str) -> Option<String> {
    google_site_of(&url::Url::parse(url).ok()?)
}

fn google_site_of(u: &url::Url) -> Option<String> {
    let host = u.host_str()?.trim_start_matches("www.").to_ascii_lowercase();
    let google = host == "google.com" || host.ends_with(".google.com") || host == "youtube.com" || host.ends_with(".youtube.com");
    (google && matches!(u.scheme(), "http" | "https") && host != "accounts.google.com" && host != "music.youtube.com").then_some(host)
}

/// The Google account an address asks for, with its site: ("youtube.com", "1") from `youtube.com/?authuser=1`,
/// ("mail.google.com", "1") from `mail.google.com/mail/u/1/`.
pub fn google_account(url: &str) -> Option<(String, String)> {
    let u = url::Url::parse(url).ok()?;
    let site = google_site_of(&u)?;
    let from_query = u.query_pairs().find(|(k, _)| k == "authuser").map(|(_, v)| v.into_owned());
    let mut segs = u.path_segments()?;
    let from_path = std::iter::from_fn(|| segs.next()).skip_while(|s| *s != "u").nth(1).map(str::to_string);
    let account = from_query.or(from_path)?;
    let ok = !account.is_empty() && account.len() <= 100 && account.chars().all(|c| c.is_ascii_alphanumeric() || "@.+_-".contains(c));
    ok.then_some((site, account))
}

/// The site an address is on, when it's a Google site that picks its account from the address and this one doesn't
/// name one yet (so the last account used there can be added).
pub fn google_site_without_account(url: &str) -> Option<String> {
    let u = url::Url::parse(url).ok()?;
    let site = google_site_of(&u)?;
    google_account(url).is_none().then_some(site)
}

/// `url` with `authuser=account` added to its query.
pub fn with_google_account(url: &str, account: &str) -> String {
    let Ok(mut u) = url::Url::parse(url) else { return url.to_string() };
    u.query_pairs_mut().append_pair("authuser", account);
    u.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn google_accounts_in_addresses() {
        assert_eq!(google_account("https://www.youtube.com/?authuser=1"), Some(("youtube.com".into(), "1".into())));
        assert_eq!(google_account("https://mail.google.com/mail/u/2/#inbox"), Some(("mail.google.com".into(), "2".into())));
        assert_eq!(google_account("https://www.youtube.com/signin?action_handle_signin=true&authuser=0&next=%2F"), Some(("youtube.com".into(), "0".into())));
        assert_eq!(google_account("https://accounts.google.com/x?authuser=1"), None);
        assert_eq!(google_account("https://example.com/?authuser=1"), None);
        assert_eq!(google_account("https://www.youtube.com/watch?v=abc"), None);
        assert_eq!(google_site_without_account("https://www.youtube.com/watch?v=abc").as_deref(), Some("youtube.com"));
        assert_eq!(google_site_without_account("https://mail.google.com/mail/u/0/"), None);
        assert_eq!(google_site_without_account("https://music.youtube.com/"), None);
        assert_eq!(with_google_account("https://www.youtube.com/watch?v=abc", "1"), "https://www.youtube.com/watch?v=abc&authuser=1");
        assert_eq!(with_google_account("https://mail.google.com/", "1"), "https://mail.google.com/?authuser=1");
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
    let pairs: Vec<(String, String)> = u.query_pairs().map(|(k, v)| (k.into_owned(), v.into_owned())).collect();
    if !pairs.iter().any(|(k, _)| hit(k)) {
        return url.to_string();
    }
    let keep: Vec<_> = pairs.into_iter().filter(|(k, _)| !hit(k)).collect();
    if keep.is_empty() {
        u.set_query(None);
    } else {
        u.query_pairs_mut().clear().extend_pairs(keep);
    }
    u.to_string()
}

#[cfg(test)]
mod tracking_tests {
    #[test]
    fn strips_only_tracking_params() {
        let p = vec!["utm_*".to_string(), "fbclid".to_string()];
        assert_eq!(super::strip_tracking("https://a.com/x?utm_source=t&id=3&fbclid=9", &p), "https://a.com/x?id=3");
        assert_eq!(super::strip_tracking("https://a.com/x?utm_medium=e", &p), "https://a.com/x");
        assert_eq!(super::strip_tracking("https://a.com/x?q=a+b&page=2", &p), "https://a.com/x?q=a+b&page=2");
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
