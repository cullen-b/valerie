//! Sign-ins come back to the copy of a project that they started in (`projects.sign_ins_come_back`). A provider knows one
//! port, mostly 3000, while a second copy runs on another. A child of app.rs (declared there) so it can use the App.
use super::{local_sites, App, Target, UserEvent};
use crate::projects;
use std::cell::{Cell, RefCell};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// How long a sign-in may take, and how long after it the site may still name the other port.
const TRIP: Duration = Duration::from_secs(15 * 60);
const SETTLE: Duration = Duration::from_secs(20);

/// What's known about the two ports of a sign-in.
#[derive(Debug, Default)]
pub struct Ports {
    who: Option<Who>,
    /// Whether the page that started it asks the other port for things (it's that page's own server, then).
    talks: Option<bool>,
}

#[derive(Debug, Clone, Copy, PartialEq)]
enum Who {
    /// Nothing runs on the other port.
    Nobody,
    /// Another folder's program; `true` = a copy of the same repository.
    Another(bool),
    /// The same project's, or one that can't be told.
    Unclear,
}

impl Ports {
    fn come_back(&self) -> bool {
        match (self.who, self.talks) {
            (None | Some(Who::Unclear), _) | (_, Some(true)) => false,
            (Some(Who::Another(copy)), None) => copy,
            _ => true,
        }
    }
}

thread_local!(static ASKED: Cell<Option<String>> = const { Cell::new(None) });

/// You (or an agent) asked for this address yourself: it opens as it is.
pub fn asked_for(url: &str) {
    ASKED.set(Some(url.to_string()));
}

struct Trip {
    home: url::Url,
    other: u16,
    since: Instant,
    back: Option<Instant>,
    ports: Arc<Mutex<Ports>>,
}

/// One page's way from a localhost site to a sign-in and back.
#[derive(Default)]
pub struct SignIn {
    last: Cell<Option<url::Url>>,
    trip: RefCell<Option<Trip>>,
}

impl SignIn {
    /// For a pop-up window, which starts where the page that opened it is.
    pub fn opened_by(page: &str) -> Self {
        SignIn { last: Cell::new(url::Url::parse(page).ok().filter(|u| projects::is_local(u.as_str()))), ..Self::default() }
    }

    /// The page of `target` goes to `url`. False: it goes back to where its sign-in started instead.
    pub fn may_go(&self, target: Target, url: &str, send: impl Fn(UserEvent)) -> bool {
        let back = self.going(url, |home, other, ports| {
            look(home, other, ports.clone());
            send(UserEvent::LeftLocalSite { target, home, other, ports });
        });
        back.map(|url| send(UserEvent::BackFromSignIn { target, url })).is_none()
    }

    /// The page goes to `url`. Gives the address to go to instead, if that's another. `left(home, other, ports)` finds
    /// out who runs on the two ports.
    pub fn going(&self, url: &str, left: impl FnOnce(u16, u16, Arc<Mutex<Ports>>)) -> Option<String> {
        let to = url::Url::parse(url).ok().filter(|u| matches!(u.scheme(), "http" | "https"))?;
        let mut trip = self.trip.borrow_mut();
        if ASKED.take().is_some_and(|a| url::Url::parse(&a).ok().as_ref() == Some(&to)) {
            *trip = None;
        }
        if !projects::is_local(url) {
            if let (Some(home), Some(other)) = (self.last.take(), port_named_in(&to, 3)) {
                let from = home.port_or_known_default().unwrap_or(80);
                if from != other {
                    let ports = Arc::<Mutex<Ports>>::default();
                    left(from, other, ports.clone());
                    *trip = Some(Trip { home, other, since: Instant::now(), back: None, ports });
                }
            }
            return None;
        }
        let port = to.port_or_known_default();
        if let Some(t) = trip.as_mut().filter(|t| Some(t.other) == port) {
            // An answer has something in it: a code, a token, an error.
            let answer = t.since.elapsed() < TRIP && (to.query().is_some() || to.fragment().is_some());
            if t.back.map_or(answer, |b| b.elapsed() < SETTLE) && known(&t.ports) {
                t.back.get_or_insert_with(Instant::now);
                let mut there = t.home.clone();
                there.set_path(to.path());
                there.set_query(to.query());
                there.set_fragment(to.fragment());
                self.last.set(Some(t.home.clone()));
                return Some(there.into());
            }
        }
        if trip.as_ref().is_some_and(|t| t.back.is_none() || t.home.port_or_known_default() != port) {
            *trip = None;
        }
        self.last.set(Some(to));
        None
    }
}

/// A provider that knows you already sends you back at once: give the look at the ports a moment.
fn known(ports: &Mutex<Ports>) -> bool {
    for _ in 0..100 {
        match ports.lock() {
            Ok(p) if p.who.is_some() => return p.come_back(),
            Ok(_) => {}
            Err(_) => return false,
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    false
}

/// The localhost port that an address names as the place to come back to (`redirect_uri=http://localhost:3000/…`).
fn port_named_in(url: &url::Url, deep: u8) -> Option<u16> {
    url.query_pairs().find_map(|(_, v)| {
        let v = url::Url::parse(&v).ok()?;
        match projects::is_local(v.as_str()) {
            true => v.port_or_known_default(),
            false if deep > 0 => port_named_in(&v, deep - 1),
            false => None,
        }
    })
}

/// The .git folder that all copies (worktrees) of a repository share.
fn shared_git(folder: &Path) -> Option<PathBuf> {
    let git = folder.join(".git");
    let at = match std::fs::read_to_string(&git) {
        Ok(text) => folder.join(text.trim().strip_prefix("gitdir:")?.trim()).ancestors().find(|p| p.ends_with(".git"))?.to_path_buf(),
        Err(_) => git,
    };
    at.canonicalize().ok()
}

fn who(home: Option<&local_sites::Site>, other: Option<&local_sites::Site>) -> Who {
    let Some(other) = other else { return Who::Nobody };
    match (home.and_then(|s| s.folder.as_deref()), other.folder.as_deref()) {
        (Some(a), Some(b)) if a != b => {
            let copy = shared_git(a).is_some_and(|g| Some(g) == shared_git(b)) || projects::repository(a).is_some_and(|r| Some(r) == projects::repository(b));
            Who::Another(copy)
        }
        _ => Who::Unclear,
    }
}

/// Find out who runs on both ports, away from the main thread.
pub fn look(home: u16, other: u16, ports: Arc<Mutex<Ports>>) {
    std::thread::spawn(move || {
        let sites = local_sites::look(&[home, other]);
        let who = who(sites.get(&home), sites.get(&other));
        if let Ok(mut p) = ports.lock() {
            p.who = Some(who);
        }
    });
}

impl App {
    /// Ask a page that is on its way to a sign-in whether it uses the port that the sign-in comes back to.
    pub(super) fn left_local_site(&self, target: Target, home: u16, other: u16, ports: Arc<Mutex<Ports>>) {
        // A pop-up's own page is the provider's: the one that opened it knows.
        let Some(v) = self.view_for(self.opener(target)) else { return };
        // The list holds 250 requests: a full one may have left it out. Another page here says nothing about it.
        let js = format!(
            "(() => {{ if ((location.port || '80') !== '{home}') return 'gone'; const all = performance.getEntriesByType('resource'); \
             return all.length > 249 || all.some(e => {{ try {{ const u = new URL(e.name); return u.port === '{other}' && u.port !== location.port }} catch {{ return false }} }}) ? 'yes' : 'no' }})()"
        );
        let heard = move |r: String| {
            if let Ok(mut p) = ports.lock() {
                p.talks = match r.trim_matches('"') {
                    "yes" => Some(true),
                    "no" => Some(false),
                    _ => None,
                };
            }
        };
        let heard = Arc::new(heard);
        let ours = heard.clone();
        #[cfg(target_os = "macos")]
        if crate::chromium_view::ask_now(v, &js, move |r| ours(r)) {
            return;
        }
        let _ = v.evaluate_script_with_callback(&js, move |r| heard(r));
    }

    pub(super) fn back_from_sign_in(&self, target: Target, url: &str) {
        let port = url::Url::parse(url).ok().and_then(|u| u.port_or_known_default()).unwrap_or_default();
        crate::log::line("projects", format!("a sign-in came back to localhost:{port} where it started, not to the port that the site gave (projects.sign_ins_come_back)"));
        match target {
            // Going there by itself keeps its tie to the page that opened it, which waits for its answer.
            Target::Popup(_) => self.run_in(target, &format!("location.replace({})", serde_json::json!(url))),
            _ => {
                if let Some(v) = self.view_for(target) {
                    let _ = v.load_url(url);
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn go(s: &SignIn, url: &str, found: (Who, Option<bool>)) -> Option<String> {
        s.going(url, |_, _, p| *p.lock().unwrap() = Ports { who: Some(found.0), talks: found.1 })
    }
    const ASK: &str = "https://github.com/login/oauth/authorize?client_id=1&redirect_uri=http%3A%2F%2Flocalhost%3A3000%2Fapi%2Fauth%2Fcallback%2Fgithub";
    const BACK: &str = "http://localhost:3000/api/auth/callback/github?code=c&state=s";

    fn trip(found: (Who, Option<bool>)) -> Option<String> {
        let s = SignIn::default();
        assert_eq!(go(&s, "http://localhost:3012/login", found), None);
        assert_eq!(go(&s, ASK, found), None);
        assert_eq!(go(&s, "https://github.com/sessions/two-factor", found), None);
        go(&s, BACK, found)
    }

    #[test]
    fn a_sign_in_comes_back_to_its_own_copy() {
        let home = Some("http://localhost:3012/api/auth/callback/github?code=c&state=s".to_string());
        assert_eq!(trip((Who::Another(true), Some(false))), home);
        assert_eq!(trip((Who::Another(true), None)), home);
        assert_eq!(trip((Who::Another(false), Some(false))), home);
        assert_eq!(trip((Who::Nobody, Some(false))), home);
    }

    #[test]
    fn a_projects_own_server_keeps_its_port() {
        for found in [(Who::Another(true), Some(true)), (Who::Another(false), None), (Who::Unclear, Some(false)), (Who::Nobody, Some(true))] {
            assert_eq!(trip(found), None, "{found:?}");
        }
    }

    #[test]
    fn the_site_may_name_the_other_port_right_after() {
        let (s, f) = (SignIn::default(), (Who::Nobody, Some(false)));
        go(&s, "http://127.0.0.1:3012/", f);
        go(&s, ASK, f);
        assert_eq!(go(&s, BACK, f).as_deref(), Some("http://127.0.0.1:3012/api/auth/callback/github?code=c&state=s"));
        assert_eq!(go(&s, "http://127.0.0.1:3012/api/auth/callback/github?code=c&state=s", f), None);
        assert_eq!(go(&s, "http://localhost:3000/dashboard", f).as_deref(), Some("http://127.0.0.1:3012/dashboard"));
        assert_eq!(go(&s, "http://localhost:4000/", f), None);
        assert_eq!(go(&s, "http://localhost:3000/dashboard", f), None);
    }

    #[test]
    fn a_pop_up_comes_back_to_the_page_that_opened_it() {
        let f = (Who::Another(true), Some(false));
        let s = SignIn::opened_by("http://localhost:3012/login");
        assert_eq!(go(&s, "about:blank", f), None);
        go(&s, ASK, f);
        assert_eq!(go(&s, BACK, f).as_deref(), Some("http://localhost:3012/api/auth/callback/github?code=c&state=s"));
        let s = SignIn::opened_by("https://example.com/");
        assert_eq!((go(&s, ASK, f), go(&s, BACK, f)), (None, None));
    }

    #[test]
    fn other_visits_are_left_alone() {
        let (s, f) = (SignIn::default(), (Who::Nobody, Some(false)));
        // Not from a localhost page.
        assert_eq!((go(&s, ASK, f), go(&s, BACK, f)), (None, None));
        // Its own port.
        assert_eq!((go(&s, ASK, f), go(&s, BACK, f)), (None, None));
        // Given up, and the other copy opened by hand.
        go(&s, "http://localhost:3012/", f);
        go(&s, ASK, f);
        assert_eq!((go(&s, "http://localhost:3000/", f), go(&s, BACK, f)), (None, None));
        go(&s, "http://localhost:3012/", f);
        go(&s, ASK, f);
        asked_for(BACK);
        assert_eq!(go(&s, BACK, f), None);
        // A link that says nothing of coming back.
        go(&s, "http://localhost:3012/", f);
        assert_eq!((go(&s, "https://example.com/?q=localhost:3000", f), go(&s, BACK, f)), (None, None));
    }

    #[test]
    fn finds_the_port_in_an_address_inside_an_address() {
        let of = |u: &str| port_named_in(&url::Url::parse(u).unwrap(), 3);
        assert_eq!(of("https://x.supabase.co/auth/v1/authorize?provider=github&redirect_to=http://localhost:3000"), Some(3000));
        assert_eq!(of("https://accounts.dev/sign-in?redirect_url=https%3A%2F%2Faccounts.dev%2Fgo%3Fto%3Dhttp%253A%252F%252Flocalhost%253A5173%252F"), Some(5173));
        assert_eq!(of("https://example.com/?u=https://example.org/"), None);
    }

    #[test]
    fn worktrees_share_a_repository() {
        let t = std::env::temp_dir().join(format!("valerie-copies-{}", std::process::id()));
        let (app, tree, other) = (t.join("app"), t.join("tree"), t.join("other"));
        std::fs::create_dir_all(app.join(".git/worktrees/tree")).unwrap();
        std::fs::create_dir_all(other.join(".git")).unwrap();
        std::fs::create_dir_all(&tree).unwrap();
        std::fs::write(tree.join(".git"), format!("gitdir: {}\n", app.join(".git/worktrees/tree").display())).unwrap();
        assert!(shared_git(&app).is_some() && shared_git(&app) == shared_git(&tree) && shared_git(&app) != shared_git(&other));
        std::fs::remove_dir_all(&t).unwrap();
    }
}
