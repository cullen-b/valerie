//! The app's side of moving over from another browser (moving.rs): reading it off the main thread, the card in the welcome
//! guide, passwords and sign-ins, Undo, Keep, and the person's agent for what couldn't be moved. A child of app.rs
//! (declared there) so it can use the App.

use super::{now, platform, send, snapshot_config, state_path, App, UserEvent};
use crate::moving::{self, Choices, Found, Here, Item, Left, Login, Record};
use crate::platform::Cookie;
use crate::{config, moving_arc, moving_ardia, moving_chrome, moving_chromium as chromium, moving_dia, moving_firefox as firefox, moving_firefox_tabs, moving_safari, moving_zen, passwords};
use serde_json::{json, Value};
use std::cell::{Cell, RefCell};
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::Sender;
use std::sync::Arc;

/// Undo is offered this long; after that the import counts as kept.
const HELD_SECONDS: u64 = 86400;
/// How long to wait for WebKit to read or write cookies.
const COOKIE_SECONDS: u64 = 300;

/// How long a key stays in memory after "Choose What Comes Over", so that the permission isn't asked for twice.
const KEY_SECONDS: u64 = 600;

/// Browsers that everything comes over from. The others still use import.rs.
const WHOLE: &[&str] = &["arc", "ardia", "brave", "chrome", "chromium", "dia", "edge", "firefox", "helium", "safari", "vivaldi", "zen"];

pub(super) fn moves(browser: &str) -> bool {
    WHOLE.contains(&browser)
}

#[derive(Default)]
pub(super) struct State {
    job: Option<Job>,
    last_job: u64,
    /// What each card shows: the step and a line about it.
    steps: BTreeMap<String, (String, String)>,
    /// Imports that aren't kept yet, when they were made, and whether they're to be kept at the next sync.
    held: Vec<(String, u64, bool)>,
    /// How many things of an Undo or a Keep are being done right now.
    finishing: usize,
    /// Chromium still has sign-ins of an import that was undone.
    leaving: bool,
    /// Profiles whose sign-ins go along when Chromium first shows a page in them.
    to_chromium: BTreeSet<String>,
    any: bool,
    /// A key that was read before the tabs were, until the passwords need it, and since when. Only ever in memory.
    key: Option<(String, Unlocked, u64)>,
    /// The browser whose card was opened by itself, for a guide that is still loading.
    pub(super) card: String,
}

struct Job {
    id: u64,
    browser: String,
    stop: Arc<AtomicBool>,
    /// Profiles that are still being signed in.
    signing: usize,
    /// When to stop waiting for WebKit's cookies, in seconds since 1970.
    cookies_by: Option<u64>,
}

/// The passwords and cookies that were read. No Debug, so they can't end up in a log.
pub struct Secrets {
    logins: Vec<Login>,
    here: usize,
    left: Vec<Left>,
    cookies: Vec<(String, Vec<Cookie>)>,
    /// Whether the cookies were read this time, and whether the passwords came from a file.
    signs_in: bool,
    from_file: bool,
}

/// A browser's key, or `refused` or `failed` and why.
type Unlocked = Result<chromium::Key, (&'static str, String)>;

pub enum Event {
    Read { job: u64, browser: String, choices: Choices, look: bool, with_logins: BTreeSet<String>, key: Option<Unlocked>, found: Result<Box<Found>, String> },
    /// Everything `apply` has to know is here; `used` are the profiles with something of the person's in them.
    Ready { job: u64, browser: String, choices: Choices, look: bool, used: BTreeSet<String>, found: Box<Found> },
    /// These logins are about to be saved: written down first, so Undo knows them whatever happens.
    Saving { job: u64, browser: String, logins: Vec<Login>, go: Sender<bool> },
    Progress { job: u64, browser: String, detail: String },
    /// Err: `refused` or `failed`, and why.
    Secrets { job: u64, browser: String, result: Result<Secrets, (&'static str, String)> },
    /// These cookies are about to be set, for the sites `brought`: written down first, like the logins.
    Signing { job: u64, browser: String, profile: String, cookies: Vec<Cookie>, brought: BTreeSet<String>, kept: BTreeSet<String> },
    SignedIn { job: u64, browser: String },
    /// Something that Undo or Keep had to do is done.
    Finished { browser: String, done: Done },
}

pub enum Done {
    /// The logins that couldn't be taken back, and the ones that couldn't be let go.
    Logins(Vec<Login>, Vec<Login>),
    /// The profile, and whether it's signed out of everything.
    Sites(String, bool),
    Chromium(String),
}

impl State {
    /// An import, an Undo or a Keep is under way.
    pub(super) fn busy(&self) -> bool {
        self.job.is_some() || self.finishing > 0
    }

    /// Imports from before Valerie last quit. Runs before anything can sync.
    pub(super) fn load() -> Self {
        let mut s = State::default();
        for mut r in moving::records() {
            if r.receipt.secrets == "working" {
                r.receipt.secrets = "stopped".into();
                if let Err(e) = r.save() {
                    crate::log::line("import", format!("couldn't save the import from {}: {e:#}", r.browser));
                }
            }
            if r.held {
                passwords::hold(&r.added.logins);
            }
            passwords::hold(&r.unfinished.take_back);
            passwords::hold(&r.unfinished.release);
        }
        chromium::drop_old_copies();
        s.refresh();
        s
    }

    fn refresh(&mut self) {
        let all = moving::records();
        self.held = all.iter().filter(|r| r.held).map(|r| (r.browser.clone(), r.at, r.keep)).collect();
        self.leaving = all.iter().any(|r| !r.unfinished.chromium.is_empty());
        self.to_chromium = all.iter().flat_map(|r| r.to_chromium.iter().cloned()).collect();
        self.any = !all.is_empty();
    }

    pub(super) fn has_held(&self) -> bool {
        !self.held.is_empty()
    }

    pub(super) fn has_any(&self) -> bool {
        self.any
    }
}

fn plural(n: usize, one: &str, many: &str) -> String {
    let digits = n.to_string();
    let mut out = String::new();
    for (i, c) in digits.chars().enumerate() {
        if i > 0 && (digits.len() - i).is_multiple_of(3) {
            out.push(',');
        }
        out.push(c);
    }
    format!("{out} {}", if n == 1 { one } else { many })
}

/// The user's `key` list from config.yaml, or the built-in one.
fn config_list(key: &str) -> anyhow::Result<Vec<serde_yaml::Value>> {
    let text = std::fs::read_to_string(config::config_path()).unwrap_or_default();
    let of = |t: &str| -> anyhow::Result<Option<Vec<serde_yaml::Value>>> { Ok(serde_yaml::from_str::<serde_yaml::Value>(t)?.get(key).and_then(|s| s.as_sequence()).cloned()) };
    Ok(match of(&text)? {
        Some(l) => l,
        None => of(config::DEFAULT_YAML)?.unwrap_or_default(),
    })
}

fn set_list(key: &str, list: &[serde_yaml::Value]) -> anyhow::Result<()> {
    config::set_setting(&[key], &serde_json::to_string(&serde_json::to_value(list)?)?)
}

fn name_of(v: &serde_yaml::Value) -> Option<&str> {
    v.get("name").and_then(|n| n.as_str())
}

/// Writes the spaces and profiles of an import into config.yaml. When they are `shared` with other devices, those still use
/// the built-in spaces.
fn settle(r: &mut Record, shared: bool) -> anyhow::Result<()> {
    let text = std::fs::read_to_string(config::config_path()).unwrap_or_default();
    let own = shared || moving::own_spaces(&text).is_some();
    let (mut profiles, mut spaces) = (config_list("profiles")?, config_list("spaces")?);
    r.overlay.profiles_on(&mut profiles);
    // From here on the settings have a list of their own, so what makes way for the other imports has to do it now.
    let others: Vec<moving::Overlay> = moving::others(&r.browser).into_iter().map(|o| o.overlay).collect();
    moving::make_way(&mut spaces, others.iter().chain([&r.overlay]), own);
    r.overlay.spaces_on(&mut spaces);
    snapshot_config(&format!("Import from {}", moving::title(&r.browser)));
    if !r.overlay.profiles.is_empty() {
        set_list("profiles", &profiles)?;
    }
    if !r.overlay.spaces.is_empty() {
        set_list("spaces", &spaces)?;
    }
    r.overlay = Default::default();
    Ok(())
}

/// The shared settings took the place of this computer's when it joined them. Spaces with tabs in them and profiles that those
/// don't have are added, or such a space would open signed in as somebody else.
fn add_own_again(state: &crate::state::State) -> anyhow::Result<bool> {
    let before = std::fs::read_to_string(config::config_dir().join("config.before-sync.yaml"))?;
    let before: serde_yaml::Value = serde_yaml::from_str(&before)?;
    let mut added = false;
    for key in ["profiles", "spaces"] {
        let mut list = config_list(key)?;
        let n = list.len();
        for v in before.get(key).and_then(|l| l.as_sequence()).into_iter().flatten() {
            let Some(name) = name_of(v) else { continue };
            let used = key == "profiles" || state.space_index(name).is_some_and(|i| !state.order(i, false).is_empty());
            if used && !list.iter().any(|x| name_of(x).is_some_and(|x| x.eq_ignore_ascii_case(name))) {
                list.push(v.clone());
            }
        }
        if list.len() > n {
            set_list(key, &list)?;
            added = true;
        }
    }
    Ok(added)
}

/// Where a browser built on Chromium keeps the key to its passwords and cookies, and its profiles.
fn vault_of(browser: &str) -> Option<(&'static str, &'static str, PathBuf)> {
    match browser {
        "arc" => Some(("Arc Safe Storage", "Arc", moving_arc::user_data(&moving_arc::folder()?))),
        "ardia" => Some(("Ardia Safe Storage", "Ardia", moving_ardia::user_data(&moving_ardia::folder()?))),
        "dia" => Some(("Dia Safe Storage", "Dia", moving_dia::user_data(&moving_dia::folder()?))),
        "chrome" => Some(("Chrome Safe Storage", "Chrome", moving_chrome::folder(browser)?)),
        "vivaldi" => Some(("Vivaldi Safe Storage", "Vivaldi", moving_chrome::folder(browser)?)),
        "edge" => Some(("Microsoft Edge Safe Storage", "Microsoft Edge", moving_chrome::folder(browser)?)),
        "brave" => Some(("Brave Safe Storage", "Brave", moving_chrome::folder(browser)?)),
        "helium" => Some(("Helium Storage Key", "Helium", moving_chrome::folder(browser)?)),
        "chromium" => Some(("Chromium Safe Storage", "Chromium", moving_chrome::folder(browser)?)),
        _ => None,
    }
}

/// Whether the key is needed before anything else: Dia locks its tabs with it, and newer Chromiums their bookmarks and tabs.
fn key_first(browser: &str) -> bool {
    browser == "dia" || vault_of(browser).is_some_and(|v| chromium::locks_bookmarks(&v.2) || chrome_like(browser) && moving_chrome::locks_tabs(&v.2))
}

/// Browsers that keep their tabs as Chrome does.
fn chrome_like(browser: &str) -> bool {
    matches!(browser, "chrome" | "vivaldi" | "edge" | "brave" | "helium" | "chromium")
}

fn read(browser: &str, key: Option<&Unlocked>) -> anyhow::Result<Found> {
    let open = key.and_then(|k| k.as_ref().ok());
    match browser {
        "arc" => moving_arc::read(&moving_arc::folder().ok_or_else(|| anyhow::anyhow!("no home folder"))?, open),
        "ardia" => moving_ardia::read(&moving_ardia::folder().ok_or_else(|| anyhow::anyhow!("no home folder"))?, open),
        "dia" => match key {
            Some(Ok(k)) => moving_dia::read(&moving_dia::folder().ok_or_else(|| anyhow::anyhow!("no home folder"))?, k),
            Some(Err((_, why))) if !why.is_empty() => anyhow::bail!("{why}"),
            _ => anyhow::bail!("Dia locks its tabs with the same key as its passwords, and the permission to read that key wasn't given"),
        },
        "zen" => {
            let (profile, others) = moving_zen::folder().ok_or_else(|| anyhow::anyhow!("Zen has no profile here"))?;
            moving_zen::read(&profile, &others)
        }
        "firefox" => {
            let (profiles, old) = moving_firefox_tabs::folders().ok_or_else(|| anyhow::anyhow!("Firefox has no profile here"))?;
            moving_firefox_tabs::read(&profiles, &old)
        }
        "safari" => moving_safari::read(&moving_safari::home().ok_or_else(|| anyhow::anyhow!("no home folder"))?),
        b if chrome_like(b) => moving_chrome::read(b, &moving_chrome::folder(b).ok_or_else(|| anyhow::anyhow!("no home folder"))?, open),
        _ => anyhow::bail!("Valerie can't read {browser} yet"),
    }
}

/// The browser's own files, for the person's agent.
fn files_of(browser: &str) -> PathBuf {
    match browser {
        "zen" => moving_zen::folder().map(|f| f.0).unwrap_or_default(),
        "firefox" => moving_firefox_tabs::folders().and_then(|f| f.0.into_iter().next()).map(|p| p.folder).unwrap_or_default(),
        "safari" => moving_safari::home().and_then(|h| Some(moving_safari::bookmarks_file(&h).parent()?.to_path_buf())).unwrap_or_default(),
        b if chrome_like(b) => moving_chrome::folder(b).unwrap_or_default(),
        _ => vault_of(browser).map(|v| v.2.parent().map(PathBuf::from).unwrap_or(v.2)).unwrap_or_default(),
    }
}

/// Where the passwords and cookies come from. `places` says which profile of Valerie's each of the browser's goes to.
enum Source {
    Chromium(chromium::Key, PathBuf),
    /// Each profile folder, and what `places` calls its containers. The first one is what's outside all of them, and gets the
    /// passwords that they share.
    Firefox(Vec<(PathBuf, Vec<(u32, String)>)>),
    /// The home folder, and the file with the exported passwords.
    Safari(PathBuf, Option<PathBuf>),
}

impl Source {
    fn passwords(&self, browser: &str, places: &BTreeMap<String, String>) -> Result<Vec<(String, chromium::Passwords)>, String> {
        match self {
            Source::Chromium(key, data) => {
                chromium::passwords_of_all(data, places, key, now() as f64).map_err(|why| why.unwrap_or_else(|| format!("{}'s key doesn't open its passwords", moving::title(browser))))
            }
            Source::Firefox(profiles) => {
                let one = |(profile, keys): &(PathBuf, Vec<(u32, String)>)| {
                    let Some(to) = keys.first().and_then(|k| places.get(&k.1)) else {
                        let any = keys.iter().find_map(|k| places.get(&k.1))?;
                        let why = "They belong to a space that you left out, and all its containers share them";
                        return Some((any.clone(), chromium::Passwords { left: vec![Left::new("other", "All saved passwords", why)], ..Default::default() }));
                    };
                    // The sign-ins aren't locked, so they come over even when the passwords can't.
                    let got = firefox::passwords(profile, browser).unwrap_or_else(|e| {
                        let what = if profiles.len() > 1 { format!("All saved passwords of the profile {to}") } else { "All saved passwords".into() };
                        chromium::Passwords { left: vec![Left::new("locked", what, format!("{e:#}"))], ..Default::default() }
                    });
                    Some((to.clone(), got))
                };
                Ok(profiles.iter().filter_map(one).collect())
            }
            // It has one list of passwords for all its profiles.
            Source::Safari(_, file) => {
                let Some(to) = places.get("DefaultProfile") else {
                    let why = "They belong to a space that you left out, and all its profiles share them";
                    return Ok(places.values().next().map(|p| (p.clone(), chromium::Passwords { left: vec![Left::new("other", "All saved passwords", why)], ..Default::default() })).into_iter().collect());
                };
                let locked = |why: String| chromium::Passwords { left: vec![Left::new("locked", "All saved passwords", why)], ..Default::default() };
                let got = match file {
                    None => locked("No other app can read them. Export them to a file, then choose that file here".into()),
                    Some(f) => moving_safari::exported(f).unwrap_or_else(|e| locked(format!("{} didn't work: {e:#}", f.file_name().unwrap_or_default().to_string_lossy()))),
                };
                Ok(vec![(to.clone(), got)])
            }
        }
    }

    /// The cookies for each of Valerie's profiles, or why they can't be read, and how many couldn't be opened.
    fn cookies(&self, places: &BTreeMap<String, String>) -> Vec<(String, anyhow::Result<(Vec<Cookie>, usize)>)> {
        match self {
            Source::Chromium(key, data) => places.iter().map(|(folder, profile)| (profile.clone(), chromium::cookies(&data.join(folder), key, now() as f64))).collect(),
            Source::Firefox(profiles) => {
                let mut out = Vec::new();
                for (profile, keys) in profiles {
                    let mut to = keys.iter().filter_map(|(c, k)| Some((c, places.get(k)?.clone())));
                    match firefox::cookies(profile, now() as f64) {
                        Ok(mut all) => out.extend(to.map(|(c, to)| (to, Ok((all.remove(c).unwrap_or_default(), 0))))),
                        Err(e) => out.extend(to.next().map(|(_, to)| (to, Err(e)))),
                    }
                }
                out
            }
            Source::Safari(home, _) => places.iter().map(|(key, profile)| (profile.clone(), moving_safari::cookies(home, key, now() as f64).map(|c| (c, 0)))).collect(),
        }
    }
}

/// The key to a browser's passwords. Runs off the main thread, because the system may stop to ask.
fn unlock(browser: &str) -> Unlocked {
    let failed = |e: String| ("failed", e);
    let (service, account, _) = vault_of(browser).ok_or_else(|| failed("Valerie doesn't know where it keeps them".into()))?;
    let name = moving::title(browser);
    // Tests of the whole app bring their own key with their made-up files.
    if let Some(k) = moving::test_folder(browser).and_then(|f| std::fs::read_to_string(f.join("test-key")).ok()) {
        if k.trim() == "refused" {
            return Err(("refused", String::new()));
        }
        return chromium::Key::new(&k).map_err(|e| failed(format!("{e:#}")));
    }
    #[cfg(target_os = "macos")]
    let secret = passwords::keychain::peek(service, account);
    #[cfg(not(target_os = "macos"))]
    let secret = passwords::keychain::get(service, account);
    match secret {
        Ok(Some(s)) => chromium::Key::new(&s).map_err(|e| failed(format!("{e:#}"))),
        Ok(None) => Err(failed(format!("{name}'s key isn't on this computer"))),
        Err(e) => {
            crate::log::line("import", format!("no permission to read {name}'s key: {e}"));
            Err(("refused", String::new()))
        }
    }
}

/// Which passwords and sign-ins to bring, and where to.
struct Wanted<'a> {
    places: &'a BTreeMap<String, String>,
    choices: &'a Choices,
    /// Logins that another import brought which isn't kept yet.
    theirs: &'a [Login],
}

/// Reads and saves the passwords, and reads the cookies. `key` is what `unlock` said, if it was asked already.
fn secrets(browser: &str, key: Option<Unlocked>, file: Option<PathBuf>, want: &Wanted, stop: &AtomicBool, tell: &dyn Fn(String), save: &dyn Fn(Vec<Login>) -> bool) -> Result<Secrets, (&'static str, String)> {
    let failed = |e: String| ("failed", e);
    if browser == "zen" {
        let (profile, _) = moving_zen::folder().ok_or_else(|| failed("Zen's profile is gone".into()))?;
        let main = moving_zen::main_profile(&profile);
        let mut keys: Vec<(u32, String)> = want.places.keys().chain([&main]).filter_map(|k| Some((k.parse().ok()?, k.clone()))).collect();
        keys.sort_by_key(|k| (k.1 != main, k.0));
        keys.dedup();
        return secrets_with(&Source::Firefox(vec![(profile, keys)]), browser, want, stop, tell, save);
    }
    if browser == "firefox" {
        let (profiles, _) = moving_firefox_tabs::folders().ok_or_else(|| failed("Firefox's profile is gone".into()))?;
        let keys = |p: &PathBuf| std::iter::once(0).chain(firefox::containers(p).into_iter().map(|c| c.0)).map(|c| (c, moving_firefox_tabs::key(p, c))).collect();
        let all = profiles.into_iter().map(|p| (p.folder.clone(), keys(&p.folder))).collect();
        return secrets_with(&Source::Firefox(all), browser, want, stop, tell, save);
    }
    if browser == "safari" {
        let home = moving_safari::home().ok_or_else(|| failed("no home folder".into()))?;
        return secrets_with(&Source::Safari(home, file), browser, want, stop, tell, save);
    }
    let key = key.unwrap_or_else(|| unlock(browser))?;
    let (_, _, data) = vault_of(browser).ok_or_else(|| failed("Valerie doesn't know where it keeps them".into()))?;
    secrets_with(&Source::Chromium(key, data), browser, want, stop, tell, save)
}

fn secrets_with(source: &Source, browser: &str, want: &Wanted, stop: &AtomicBool, tell: &dyn Fn(String), save: &dyn Fn(Vec<Login>) -> bool) -> Result<Secrets, (&'static str, String)> {
    let failed = |e: String| ("failed", e);
    let Wanted { places, choices, theirs } = *want;
    let mut out = Secrets { logins: Vec::new(), here: 0, left: Vec::new(), cookies: Vec::new(), signs_in: choices.sign_ins, from_file: matches!(source, Source::Safari(_, Some(_))) };
    let stopped = || stop.load(Ordering::Relaxed);
    if choices.passwords {
        let mut mine: HashMap<(String, String, String), Option<String>> = HashMap::new();
        let vaults: Vec<String> = places.values().cloned().collect::<BTreeSet<_>>().into_iter().collect();
        for e in passwords::try_list(&vaults).map_err(|e| failed(format!("Valerie couldn't look up its own saved passwords: {e}")))? {
            let pw = passwords::password_quiet(&e);
            mine.insert((e.vault, e.origin, e.username), pw);
        }
        let mut new: Vec<(Login, String)> = Vec::new();
        // Here already from another import: noted for this one too, so that undoing one leaves it for the other.
        let mut both: Vec<Login> = Vec::new();
        for (profile, got) in source.passwords(browser, places).map_err(failed)? {
            out.left.extend(got.left);
            for p in got.all {
                let host = crate::filters::host_of(&p.origin).to_string();
                let l = Login { vault: profile.clone(), origin: p.origin.clone(), username: p.username.clone(), modified: p.modified };
                if passwords::touched(&l) == Some(true) {
                    out.left.push(Left::new("login", host, "You deleted it in Valerie before, so it stayed away"));
                    continue;
                }
                match mine.get(&(profile.clone(), p.origin.clone(), p.username.clone())) {
                    Some(Some(have)) if *have == p.password => {
                        out.here += 1;
                        both.extend(theirs.iter().any(|t| moving::same_login(t, &l)).then_some(l));
                    }
                    Some(Some(_)) => out.left.push(Left::new("login", host, "Valerie already has another password for it, and kept that one")),
                    Some(None) => out.left.push(Left::new("login", host, "Valerie already has a password for it, and kept that one")),
                    None if passwords::touched(&l).is_some() => out.left.push(Left::new("login", host, "Valerie had it before and it was removed, so it stayed away")),
                    None => {
                        mine.insert((profile.clone(), p.origin.clone(), p.username.clone()), Some(p.password.clone()));
                        new.push((l, p.password));
                    }
                }
            }
        }
        if stopped() || !save(new.iter().map(|n| n.0.clone()).chain(both).collect()) {
            return Err(("stopped", String::new()));
        }
        let all = new.len();
        for (i, (l, pw)) in new.into_iter().enumerate() {
            if stopped() {
                return Err(("stopped", String::new()));
            }
            if i % 25 == 0 {
                tell(format!("Saving passwords: {} of {}", i + 1, plural(all, "password", "passwords")));
            }
            if passwords::touched(&l).is_some() {
                out.left.push(Left::new("login", crate::filters::host_of(&l.origin), "You changed it in Valerie meanwhile, and that one stayed"));
                continue;
            }
            match passwords::save_held(&l.vault, &l.origin, &l.username, &pw) {
                Ok(()) => {
                    out.here += 1;
                    out.logins.push(l);
                }
                Err(e) => out.left.push(Left::new("login", crate::filters::host_of(&l.origin), format!("It couldn't be saved: {e}"))),
            }
        }
    }
    if choices.sign_ins {
        tell("Bringing your sign-ins".into());
        for (profile, got) in source.cookies(places) {
            match got {
                Ok((cookies, bad)) => {
                    if bad > 0 {
                        out.left.push(Left::new("other", plural(bad, "cookie", "cookies"), "It couldn't be opened, so a site may ask you to sign in again"));
                    }
                    out.cookies.push((profile, cookies));
                }
                Err(e) => out.left.push(Left::new("other", format!("Sign-ins of the profile {profile}"), format!("Valerie couldn't read them: {e:#}"))),
            }
        }
    }
    Ok(out)
}

/// Titles and folders for the preview.
fn outline(items: &[Item]) -> Vec<Value> {
    items
        .iter()
        .map(|i| match i {
            Item::Tab { title, url, .. } => json!({ "t": if title.is_empty() { url } else { title } }),
            Item::Folder { name, children, .. } => json!({ "f": name, "in": outline(children) }),
            Item::Split { children, .. } => json!({ "s": outline(children) }),
        })
        .collect()
}

impl App {
    fn import_job(&mut self, browser: &str) -> Option<u64> {
        if self.moving.finishing > 0 {
            self.toast("Valerie is still finishing the last import. Try again in a moment");
            return None;
        }
        if let Some(j) = &self.moving.job {
            let what = if j.stop.load(Ordering::Relaxed) { "Valerie is still stopping the last import" } else { "An import is already running" };
            self.toast(what);
            return None;
        }
        self.moving.last_job += 1;
        let id = self.moving.last_job;
        self.moving.job = Some(Job { id, browser: browser.into(), stop: Default::default(), signing: 0, cookies_by: None });
        Some(id)
    }

    /// Whether this job still runs. One that Undo stopped only cleans up after itself.
    fn import_runs(&self, id: u64) -> bool {
        self.moving.job.as_ref().is_some_and(|j| j.id == id && !j.stop.load(Ordering::Relaxed))
    }

    fn import_step(&mut self, browser: &str, step: &str, detail: impl Into<String>) {
        self.moving.steps.insert(browser.into(), (step.into(), detail.into()));
        let view = self.import_view(browser);
        self.welcome_send(&json!({ "type": "moving", "source": browser, "moving": view }));
    }

    fn import_failed(&mut self, browser: &str, why: &str) {
        self.moving.job = None;
        self.moving.key = None;
        crate::log::line("import", format!("{browser}: {why}"));
        self.import_step(browser, "failed", why);
        if !self.welcome_open {
            self.toast(&format!("Nothing came over from {}: {why}", moving::title(browser)));
        }
    }

    /// The card for one browser.
    pub(super) fn import_view(&self, browser: &str) -> Value {
        let rec = moving::record(browser);
        let (step, detail) = match (self.moving.steps.get(browser), &rec) {
            (Some(s), _) => s.clone(),
            (None, Some(r)) if r.receipt.undone => ("undone".into(), String::new()),
            (None, Some(_)) => ("done".into(), String::new()),
            (None, None) => Default::default(),
        };
        // The permission that the key needs, unless it was asked for already; `first`: before anything can be shown.
        let asks = vault_of(browser).is_some() && self.moving.key.as_ref().is_none_or(|k| k.0 != browser);
        json!({
            "title": moving::title(browser), "asks": asks, "first": asks && key_first(browser), "locks_tabs": browser == "dia", "step": step, "detail": detail,
            "access": step == "failed" && detail == moving_safari::NO_ACCESS, "file": browser == "safari",
            "held": rec.as_ref().is_some_and(|r| r.held && !r.keep),
            "waiting": rec.as_ref().is_some_and(|r| r.held && r.keep),
            "everything": rec.as_ref().is_some_and(|r| r.receipt.everything()),
            "receipt": rec.map(|r| r.receipt),
        })
    }

    /// For the welcome guide: the browsers everything comes over from, with what happened already.
    pub(super) fn import_cards(&self) -> Value {
        Value::Object(WHOLE.iter().map(|b| (b.to_string(), self.import_view(b))).collect())
    }

    pub(super) fn import_card(&mut self, browser: &str) {
        self.close_bar();
        self.open_welcome();
        self.welcome_only = Some("import".into());
        self.moving.card = browser.into();
        self.welcome_send(&json!({ "type": "only", "step": "import", "source": browser }));
    }

    /// Reads the browser: to `look` at what would come over, or to bring it.
    pub(super) fn import_start(&mut self, browser: &str, mut choices: Choices, look: bool) {
        let Some(job) = self.import_job(browser) else { return };
        let c = &self.config.import;
        choices.passwords &= c.passwords && self.config.passwords.enabled;
        choices.sign_ins &= c.sign_ins;
        choices.open_tabs &= c.open_tabs;
        choices.history &= self.config.history.import;
        self.import_step(browser, if look { "looking" } else { "reading" }, "");
        let (p, browser) = (self.proxy.clone(), browser.to_string());
        let vaults: Vec<String> = self.config.profiles.iter().map(|p| p.name.clone()).collect();
        // Given already, to look at what would come over.
        let key = self.moving.key.take().filter(|k| k.0 == browser && k.1.is_ok()).map(|k| k.1);
        std::thread::spawn(move || {
            let key = key.or_else(|| key_first(&browser).then(|| unlock(&browser)));
            // A file that nobody has seen before mustn't leave the card at "Reading…" for ever.
            let found = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| read(&browser, key.as_ref()))).unwrap_or_else(|_| Err(anyhow::anyhow!("its files aren't in a form that Valerie knows")));
            let found = found.map(Box::new).map_err(|e| format!("{e:#}"));
            let with_logins = passwords::list(&vaults).into_iter().map(|e| e.vault).collect();
            send(&p, UserEvent::Moving(Event::Read { job, browser, choices, look, with_logins, key, found }));
        });
    }

    pub(super) fn moving_event(&mut self, ev: Event) {
        match ev {
            Event::Read { job, browser, choices, look, with_logins, key, found } => {
                if !self.import_runs(job) {
                    return self.import_ended(job);
                }
                let found = match found {
                    Ok(f) => f,
                    Err(e) => return self.import_failed(&browser, &e),
                };
                self.moving.key = key.map(|k| (browser.clone(), k, now()));
                self.import_wait_for_cookies();
                // Which profiles have anything of the person's: logins, cookies, or data in Chromium.
                let mut used = with_logins;
                let profiles: Vec<String> = self.config.profiles.iter().map(|p| p.name.clone()).collect();
                #[cfg(target_os = "macos")]
                used.extend(profiles.iter().filter(|p| crate::chromium::profiles().join(crate::chromium::profile_folder(p)).is_dir()).cloned());
                let (left, used) = (Rc::new(Cell::new(profiles.len())), Rc::new(RefCell::new(std::mem::take(&mut used))));
                let then = Rc::new(Cell::new(Some((browser, choices, found, self.proxy.clone()))));
                if profiles.is_empty() {
                    if let Some((browser, choices, found, p)) = then.take() {
                        send(&p, UserEvent::Moving(Event::Ready { job, browser, choices, look, used: used.take(), found }));
                    }
                }
                for name in profiles {
                    let (left, used, then) = (left.clone(), used.clone(), then.clone());
                    platform::sites_with_cookies(&name.clone(), move |sites| {
                        if !sites.is_empty() {
                            used.borrow_mut().insert(name);
                        }
                        left.set(left.get() - 1);
                        if left.get() == 0 {
                            if let Some((browser, choices, found, p)) = then.take() {
                                send(&p, UserEvent::Moving(Event::Ready { job, browser, choices, look, used: used.take(), found }));
                            }
                        }
                    });
                }
            }
            Event::Ready { job, browser, choices, look, used, found } => {
                if !self.import_runs(job) {
                    return self.import_ended(job);
                }
                if let Some(by) = self.moving.job.as_mut().and_then(|j| j.cookies_by.take()) {
                    let took = (now() + COOKIE_SECONDS).saturating_sub(by);
                    if took > 5 {
                        crate::log::line("import", format!("{browser}: looking up cookies took {took} s"));
                    }
                }
                if look {
                    self.moving.job = None;
                    return self.import_preview(&browser, &found, &used);
                }
                if let Err(e) = self.import_apply(&browser, &found, &choices, used) {
                    return self.import_failed(&browser, &format!("{e:#}. Valerie is as it was before"));
                }
                self.import_secrets(job, &browser, choices, None);
            }
            Event::Saving { job, browser, logins, go } => {
                let mut ok = self.import_runs(job);
                if let Some(mut r) = moving::record(&browser).filter(|r| ok && r.held) {
                    passwords::hold(&logins);
                    let new: Vec<Login> = logins.into_iter().filter(|l| !r.added.logins.iter().any(|x| moving::same_login(x, l))).collect();
                    r.added.logins.extend(new);
                    if let Err(e) = r.save() {
                        crate::log::line("import", format!("couldn't note the logins: {e:#}"));
                        ok = false;
                    }
                } else {
                    // Kept already (it was unlocked later): they're ordinary logins from the start.
                    ok = ok && moving::record(&browser).is_some();
                }
                let _ = go.send(ok);
            }
            Event::Progress { job, browser, detail } => {
                if self.import_runs(job) {
                    self.import_step(&browser, "logins", detail);
                }
            }
            Event::Secrets { job, browser, result } => self.import_secrets_read(job, &browser, result),
            Event::Signing { job, browser, profile, cookies, brought, kept } => {
                let Some(mut r) = moving::record(&browser).filter(|_| self.import_runs(job)) else { return self.import_signed(job, &browser) };
                {
                    // An import before this one signed some of them in.
                    let theirs = moving::others(&browser);
                    let (ours, kept): (Vec<String>, Vec<String>) = kept.into_iter().partition(|s| {
                        let site = (profile.clone(), s.clone());
                        r.added.sites.contains(&site) || theirs.iter().any(|o| o.held && o.added.sites.contains(&site))
                    });
                    r.receipt.sites += brought.len() + ours.len();
                    if !kept.is_empty() {
                        r.receipt.notes.push(format!("{} in {profile} had cookies in Valerie already, so nothing changed there.", plural(kept.len(), "site", "sites")));
                    }
                    #[cfg(target_os = "macos")]
                    if !brought.is_empty() && !crate::chromium::profiles().join(crate::chromium::profile_folder(&profile)).is_dir() {
                        r.to_chromium.insert(profile.clone());
                    }
                    if r.held {
                        r.added.sites.extend(brought.into_iter().chain(ours).map(|s| (profile.clone(), s)));
                    }
                    if let Err(e) = r.save() {
                        crate::log::line("import", format!("couldn't note the sign-ins: {e:#}"));
                        return self.import_signed(job, &browser);
                    }
                }
                let p = self.proxy.clone();
                platform::bring_cookies(&profile, cookies, move || send(&p, UserEvent::Moving(Event::SignedIn { job, browser })));
            }
            Event::SignedIn { job, browser } => self.import_signed(job, &browser),
            Event::Finished { browser, done } => {
                if !matches!(done, Done::Chromium(_)) {
                    self.moving.finishing = self.moving.finishing.saturating_sub(1);
                }
                let Some(mut r) = moving::record(&browser) else { return };
                match done {
                    Done::Logins(back, keep) => (r.unfinished.take_back, r.unfinished.release) = (back, keep),
                    Done::Sites(p, true) => drop(r.unfinished.sites.remove(&p)),
                    Done::Sites(_, false) => return,
                    Done::Chromium(p) => drop(r.unfinished.chromium.remove(&p)),
                }
                if let Err(e) = r.save() {
                    crate::log::line("import", format!("couldn't note what is done: {e:#}"));
                }
                self.moving.refresh();
            }
        }
    }

    /// Does what Undo and Keep wrote down to do.
    fn import_finish(&mut self, rec: &Record) {
        // A job that is still stopping may save one more login or cookie, so this waits for `import_ended`.
        if self.moving.job.as_ref().is_some_and(|j| j.browser == rec.browser) {
            return;
        }
        let u = &rec.unfinished;
        if !(u.take_back.is_empty() && u.release.is_empty()) {
            self.moving.finishing += 1;
            let (p, browser, back, keep) = (self.proxy.clone(), rec.browser.clone(), u.take_back.clone(), u.release.clone());
            std::thread::spawn(move || {
                let done = Done::Logins(passwords::take_back(&back), passwords::release(&keep));
                send(&p, UserEvent::Moving(Event::Finished { browser, done }));
            });
        }
        for (profile, sites) in &u.sites {
            self.moving.finishing += 1;
            let (p, browser, name) = (self.proxy.clone(), rec.browser.clone(), profile.clone());
            platform::forget_sites(profile, sites.clone(), move |all| send(&p, UserEvent::Moving(Event::Finished { browser, done: Done::Sites(name, all) })));
        }
    }

    /// Valerie quit before an Undo or a Keep was done: it goes on now.
    pub(super) fn import_resume(&mut self) {
        for r in moving::records() {
            if r.undoing {
                self.import_undo(Some(r.browser));
            } else {
                self.import_finish(&r);
            }
        }
    }

    /// Before other devices' spaces come in: one of theirs with the name of a space that isn't kept yet is another space, so
    /// ours gets another name. And after joining, what the shared settings don't have is added to them.
    pub(super) fn import_make_room(&mut self, devices: &[crate::sync::DeviceTabs], joined: bool) {
        let mut changed = false;
        if joined {
            match add_own_again(&self.state) {
                Ok(added) => changed = added,
                Err(e) => crate::log::line("sync", format!("couldn't add this computer's spaces to the shared settings: {e:#}")),
            }
        }
        if !self.state.held_spaces.is_empty() {
            let recs = moving::records();
            // The person gave one another name, which the record has already.
            let gone = |n: &String| self.state.space_index(n).is_none() && !recs.iter().any(|r| r.added.spaces.contains(n));
            if self.state.held_spaces.iter().any(gone) {
                let held = recs.iter().filter(|r| self.moving.held.iter().any(|h| h.0 == r.browser)).flat_map(|r| &r.added.spaces);
                let now: Vec<String> = held.filter(|n| self.state.space_index(n).is_some()).cloned().collect();
                let left: std::collections::BTreeSet<String> = self.state.held_spaces.iter().filter(|n| !gone(n)).cloned().chain(now).collect();
                self.state.held_spaces = left;
                self.dirty = true;
            }
            let mut theirs: Vec<String> = devices.iter().flat_map(|d| d.spaces.iter().map(|s| s.name.clone())).collect();
            for s in config_list("spaces").unwrap_or_default() {
                let Some(n) = name_of(&s).map(str::to_string) else { continue };
                // Somebody may have written our own space into the file.
                let ours = recs.iter().flat_map(|r| &r.overlay.spaces).any(|o| o.name == n && o.profile.as_deref() == s.get("profile").and_then(|p| p.as_str()));
                if !ours && moving::own_spaces(&std::fs::read_to_string(config::config_path()).unwrap_or_default()).is_some() {
                    theirs.push(n);
                }
            }
            let has = |n: &str| theirs.iter().any(|t| t.eq_ignore_ascii_case(n));
            for old in self.state.held_spaces.clone().into_iter().filter(|n| has(n)) {
                let Some(i) = self.state.space_index(&old) else { continue };
                let browser = recs.iter().find(|r| r.added.spaces.contains(&old)).map_or("arc", |r| r.browser.as_str());
                let new = moving::unique(&old, browser, |n| has(n) || self.state.space_index(n).is_some());
                crate::log::line("import", format!("another device has a space {old:?}, so the imported one is {new:?} now"));
                moving::renamed(&old, &new);
                self.state.held_spaces.remove(&old);
                self.state.held_spaces.insert(new.clone());
                self.state.spaces[i].name = new;
                changed = true;
            }
        }
        if changed {
            self.save();
            self.reload_config();
        }
    }

    /// The thread of a job that Undo stopped has ended: now nothing comes after what Undo takes away.
    fn import_ended(&mut self, job: u64) {
        if let Some(r) = self.moving.job.take_if(|j| j.id == job).and_then(|j| moving::record(&j.browser)) {
            self.import_finish(&r);
        }
    }

    fn import_preview(&mut self, browser: &str, found: &Found, used: &BTreeSet<String>) {
        self.moving.steps.remove(browser);
        let name = |key: &str| found.profiles.iter().find(|p| p.0 == key).map(|p| p.1.clone()).unwrap_or_default();
        let spaces: Vec<Value> = found
            .spaces
            .iter()
            .map(|s| json!({ "id": s.id, "name": if s.name.is_empty() { name(&s.profile) } else { s.name.clone() }, "icon": s.icon, "profile": name(&s.profile),
                "count": moving::count(&s.pinned), "open": moving::count(&s.open).tabs, "pinned": outline(&s.pinned) }))
            .collect();
        let tabs = |l: &[(String, Vec<Item>)]| l.iter().map(|x| moving::count(&x.1).tabs).sum::<usize>();
        // A profile of the person's own with the same name: they may say it's the same account.
        let join: Vec<Value> = found
            .profiles
            .iter()
            .filter_map(|(key, n)| self.config.profiles.iter().find(|p| p.name.eq_ignore_ascii_case(n) && used.contains(&p.name)).map(|p| json!({ "key": key, "name": n, "to": p.name })))
            .collect();
        let look = json!({ "spaces": spaces, "favorites": tabs(&found.favorites), "bookmarks": tabs(&found.bookmarks), "history": found.pages(|_| true).len(), "join": join,
            "passwords": self.config.import.passwords && self.config.passwords.enabled, "sign_ins": self.config.import.sign_ins, "open_tabs": self.config.import.open_tabs, "with_history": self.config.history.import });
        self.welcome_send(&json!({ "type": "moving_look", "source": browser, "look": look, "moving": self.import_view(browser) }));
    }

    /// Whether other devices share these settings.
    fn syncs(&self) -> bool {
        !self.config.sync.repo.is_empty()
    }

    fn import_apply(&mut self, browser: &str, found: &Found, choices: &Choices, used: BTreeSet<String>) -> anyhow::Result<()> {
        let started = std::time::Instant::now();
        let text = std::fs::read_to_string(config::config_path()).unwrap_or_default();
        let here = Here {
            profiles: self.config.profiles.iter().map(|p| p.name.clone()).collect(),
            spaces: self.config.spaces.clone(),
            own_spaces: moving::own_spaces(&text).is_some(),
            shared: self.syncs(),
            favorites_row: self.config.sidebar.favorites,
            used_profiles: used,
            split_max: self.config.layout.split_max_panes,
            others: moving::others(browser),
        };
        let before = self.state.clone();
        let last = moving::record(browser);
        let done = moving::apply(&mut self.state, &here, found, choices, last.clone(), now()).and_then(|mut rec| {
            rec.receipt.secrets = if choices.passwords || choices.sign_ins { "working" } else { "off" }.into();
            // Without its record an import can't be taken back, so both are saved or neither.
            rec.save()?;
            self.state.save(&state_path())?;
            Ok(rec)
        });
        let rec = match done {
            Ok(r) => r,
            Err(e) => {
                self.state = before;
                self.save();
                if let Err(e) = last.map_or_else(|| moving::forget(browser), |r| r.save()) {
                    crate::log::line("import", format!("couldn't put the notes about the import back: {e:#}"));
                }
                return Err(e);
            }
        };
        let r = &rec.receipt;
        crate::log::event("import", format!("{browser}: {} of {} tabs, {} folders, {} splits, {} spaces, {} bookmarks, {} pages of history in {} ms", r.here.tabs, r.found.tabs, r.here.folders, r.here.splits, r.here.spaces, r.bookmarks, r.history, started.elapsed().as_millis()));
        self.moving.refresh();
        self.dirty = true;
        self.reload_config();
        self.switch_space(self.state.active_space);
        self.render();
        Ok(())
    }

    /// The second half: passwords and sign-ins, which need the system's permission.
    fn import_secrets(&mut self, job: u64, browser: &str, choices: Choices, file: Option<PathBuf>) {
        if !choices.passwords && !choices.sign_ins {
            return self.import_finished(browser);
        }
        self.import_step(browser, "logins", "");
        let Some(rec) = moving::record(browser) else { return self.import_failed(browser, "Valerie lost its notes about this import") };
        let Some(stop) = self.moving.job.as_ref().map(|j| j.stop.clone()) else { return };
        let key = self.moving.key.take().filter(|k| k.0 == browser).map(|k| k.1);
        // Only the profiles that came along this time.
        let places: BTreeMap<String, String> = rec.profiles.into_iter().filter(|p| rec.brought.contains(&p.0)).collect();
        let theirs: Vec<Login> = moving::others(browser).into_iter().filter(|r| r.held).flat_map(|r| r.added.logins).collect();
        let (p, browser) = (self.proxy.clone(), browser.to_string());
        std::thread::spawn(move || {
            let want = Wanted { places: &places, choices: &choices, theirs: &theirs };
            let bring = || secrets(
                &browser,
                key,
                file,
                &want,
                &stop,
                &|detail| send(&p, UserEvent::Moving(Event::Progress { job, browser: browser.clone(), detail })),
                &|logins| {
                    let (go, wait) = std::sync::mpsc::channel();
                    send(&p, UserEvent::Moving(Event::Saving { job, browser: browser.clone(), logins, go }));
                    wait.recv().unwrap_or(false)
                },
            );
            let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(bring)).unwrap_or_else(|_| Err(("failed", "Its files aren't in a form that Valerie knows".into())));
            send(&p, UserEvent::Moving(Event::Secrets { job, browser, result }));
        });
    }

    /// "Unlock Passwords and Sign-Ins", after the permission was refused or Valerie quit in between.
    /// `file`: exported passwords that the person chose, for a browser whose passwords no other app can read.
    fn import_unlock(&mut self, browser: &str, file: Option<PathBuf>) {
        let Some(mut rec) = moving::record(browser).filter(|r| !r.receipt.undone) else { return };
        let mut choices = rec.choices.clone();
        // Then the key opens tabs or bookmarks as well, so everything is read again. What's here already stays as it is.
        if key_first(browser) {
            return self.import_start(browser, choices, false);
        }
        let Some(job) = self.import_job(browser) else { return };
        // Only the passwords were missing: a site that the person signed out of since stays that way.
        choices.sign_ins &= !["locked", "done"].contains(&rec.receipt.secrets.as_str());
        choices.passwords |= file.is_some();
        rec.receipt.secrets = "working".into();
        if let Err(e) = rec.save() {
            return self.import_failed(browser, &format!("{e:#}"));
        }
        let c = &self.config.import;
        choices.passwords &= c.passwords && self.config.passwords.enabled;
        choices.sign_ins &= c.sign_ins;
        self.import_secrets(job, browser, choices, file);
    }

    fn import_secrets_read(&mut self, job: u64, browser: &str, result: Result<Secrets, (&'static str, String)>) {
        if !self.import_runs(job) {
            return self.import_ended(job);
        }
        let Some(mut rec) = moving::record(browser) else { return self.import_failed(browser, "Valerie lost its notes about this import") };
        match result {
            Err((how, why)) => {
                rec.receipt.secrets = how.into();
                if !why.is_empty() {
                    crate::log::line("import", format!("{browser}: {why}"));
                    rec.receipt.notes.push(format!("{why}."));
                }
                self.moving.job = None;
                if let Err(e) = rec.save() {
                    crate::log::line("import", format!("couldn't save the import: {e:#}"));
                }
                self.import_finished(browser);
            }
            Ok(s) => {
                rec.receipt.left.retain(|l| l.kind != "login" && l.kind != "locked");
                let new: Vec<Left> = s.left.into_iter().filter(|l| l.kind == "login" || !rec.receipt.left.contains(l)).collect();
                rec.receipt.left.extend(new);
                rec.receipt.passwords = s.here;
                if s.signs_in {
                    rec.receipt.sites = 0;
                }
                let locked = rec.receipt.left.iter().any(|l| l.kind == "locked");
                if s.from_file && !locked {
                    rec.file_passwords = s.here;
                } else if locked && rec.file_passwords > 0 {
                    // Those from the file are here since an earlier time.
                    rec.receipt.left.retain(|l| l.kind != "locked");
                    rec.receipt.passwords = rec.file_passwords;
                }
                if !rec.held {
                    // Unlocked after the import was kept: nothing to hold back.
                    let logins = s.logins.clone();
                    std::thread::spawn(move || passwords::release(&logins));
                }
                if let Err(e) = rec.save() {
                    crate::log::line("import", format!("couldn't save the import: {e:#}"));
                }
                if let Some(j) = &mut self.moving.job {
                    j.signing = s.cookies.len() + 1;
                }
                self.import_wait_for_cookies();
                for (profile, cookies) in s.cookies {
                    let (p, browser) = (self.proxy.clone(), browser.to_string());
                    platform::cookies_to_bring(&profile.clone(), cookies, move |cookies, brought, kept| send(&p, UserEvent::Moving(Event::Signing { job, browser, profile, cookies, brought, kept })));
                }
                self.import_signed(job, browser);
            }
        }
    }

    fn import_wait_for_cookies(&mut self) {
        if let Some(j) = &mut self.moving.job {
            j.cookies_by = Some(now() + COOKIE_SECONDS);
        }
    }

    /// WebKit didn't answer about cookies in time: the import ends instead of showing "Moving…" for ever.
    fn import_waited_enough(&mut self) {
        let Some(j) = self.moving.job.take_if(|j| j.cookies_by.is_some_and(|by| now() > by)) else { return };
        crate::log::line("import", format!("{}: the cookies didn't answer in {COOKIE_SECONDS} seconds", j.browser));
        if j.stop.load(Ordering::Relaxed) {
            if let Some(r) = moving::record(&j.browser) {
                self.import_finish(&r);
            }
            return;
        }
        if j.signing == 0 {
            return self.import_failed(&j.browser, "Valerie couldn't check which sites you're signed in to here. Restart Valerie and try again");
        }
        if let Some(mut rec) = moving::record(&j.browser) {
            rec.receipt.secrets = "failed".into();
            if let Err(e) = rec.save() {
                crate::log::line("import", format!("couldn't save the import: {e:#}"));
            }
        }
        self.import_finished(&j.browser);
    }

    /// One more profile is signed in; the last one ends the import.
    fn import_signed(&mut self, job: u64, browser: &str) {
        let Some(j) = self.moving.job.as_mut().filter(|j| j.id == job) else { return };
        j.signing = j.signing.saturating_sub(1);
        if j.signing > 0 {
            return;
        }
        if j.stop.load(Ordering::Relaxed) {
            return self.import_ended(job);
        }
        if let Some(mut rec) = moving::record(browser) {
            rec.receipt.secrets = if rec.receipt.left.iter().any(|l| l.kind == "locked") { "locked" } else { "done" }.into();
            let note = "Some sites tie a sign-in to the browser it was made in, so a few may ask you to sign in again.";
            if rec.receipt.sites > 0 && !rec.receipt.notes.iter().any(|n| n == note) {
                rec.receipt.notes.push(note.into());
            }
            if let Err(e) = rec.save() {
                crate::log::line("import", format!("couldn't save the import: {e:#}"));
            }
        }
        self.import_finished(browser);
    }

    fn import_finished(&mut self, browser: &str) {
        self.moving.job = None;
        self.moving.key = None;
        self.moving.refresh();
        self.import_step(browser, "done", "");
        self.dirty = true;
        let Some(rec) = moving::record(browser) else { return };
        let r = &rec.receipt;
        crate::log::event("import", format!("{browser}: {} passwords, {} sites with sign-ins ({}), {} things left over", r.passwords, r.sites, r.secrets, r.left.len()));
        if !self.welcome_open {
            let name = moving::title(browser);
            self.toast(&if r.everything() { format!("Everything came over from {name}") } else { format!("Your things came over from {name}. \"Import Receipt\" in the command bar lists what didn't") });
        }
    }

    /// The import that a command means: the one it names, or the newest that fits.
    fn import_named(&self, source: Option<String>, held: bool) -> Option<Record> {
        match source {
            Some(s) => moving::record(&s).filter(|r| r.held || !held),
            None => moving::records().into_iter().filter(|r| r.held || !held).max_by_key(|r| r.at),
        }
    }

    pub(super) fn import_receipt(&mut self, source: Option<String>) {
        match self.import_named(source, false) {
            Some(r) => self.import_card(&r.browser),
            None => self.toast("Nothing was imported yet"),
        }
    }

    pub(super) fn import_undo(&mut self, source: Option<String>) {
        let Some(mut rec) = self.import_named(source, true) else { return self.toast("There's no import to undo") };
        let browser = rec.browser.clone();
        if let Some(j) = self.moving.job.as_ref().filter(|j| j.browser == browser) {
            j.stop.store(true, Ordering::Relaxed);
        }
        let mut others = moving::others(&browser);
        let (before, noted) = (self.state.clone(), rec.clone());
        let got = moving::hand_over(&mut rec, &mut others);
        if let Some(e) = others.iter().filter(|o| got.contains(&o.browser)).find_map(|o| o.save().err()) {
            crate::log::line("import", format!("couldn't start undoing the import from {browser}: {e:#}"));
            return self.toast(&format!("Couldn't undo it: {e:#}"));
        }
        let added = rec.added.clone();
        rec.undoing = true;
        if let Err(e) = rec.save() {
            crate::log::line("import", format!("couldn't start undoing the import from {browser}: {e:#}"));
            return self.toast(&format!("Couldn't undo it: {e:#}"));
        }
        let own = moving::own_spaces(&std::fs::read_to_string(config::config_path()).unwrap_or_default()).is_some();
        let (gone, mut unused) = moving::undo(&mut self.state, &mut rec, &others, own);
        let removed: BTreeSet<&String> = added.spaces.iter().filter(|n| self.state.space_index(n).is_none()).collect();
        // A profile that the person has given to a space of their own, or saved a login in, stays.
        let with_logins = passwords::with_own_logins(&unused);
        let theirs = |p: &String| with_logins.contains(p) || others.iter().any(|o| o.profiles.values().any(|x| x == p)) || self.config.spaces.iter().any(|s| s.profile.as_ref() == Some(p) && !removed.contains(&s.name));
        rec.overlay.profiles.extend(unused.iter().filter(|p| theirs(p)).cloned());
        unused.retain(|p| !theirs(p));
        // What stays is the person's now.
        self.state.release(&added.spaces, &added.tabs.keys().chain(&added.folders).copied().collect());
        (rec.held, rec.keep, rec.undoing) = (false, false, false);
        rec.to_chromium.clear();
        // What another import brought as well stays until that one is undone, too.
        let shared = |l: &Login| others.iter().any(|o| o.held && o.added.logins.iter().any(|x| moving::same_login(x, l)));
        rec.unfinished.take_back = added.logins.into_iter().filter(|l| !shared(l)).collect();
        for (p, s) in added.sites.into_iter().filter(|s| !others.iter().any(|o| o.held && o.added.sites.contains(s))) {
            if added.chromium.contains(&p) && !unused.contains(&p) {
                rec.unfinished.chromium.entry(p.clone()).or_default().insert(s.clone());
            }
            rec.unfinished.sites.entry(p).or_default().insert(s);
        }
        let written = self.state.save(&state_path()).and_then(|()| if rec.overlay.is_empty() { Ok(()) } else { settle(&mut rec, self.syncs()) });
        if let Err(e) = written.and_then(|()| rec.save()) {
            self.state = before;
            self.save();
            if let Err(e) = noted.save() {
                crate::log::line("import", format!("couldn't put the notes about the import back: {e:#}"));
            }
            crate::log::line("import", format!("couldn't undo the import from {browser}: {e:#}"));
            return self.toast(&format!("Couldn't undo it: {e:#}"));
        }
        // Only an open page can sign Chromium out, so this comes before the pages go.
        #[cfg(target_os = "macos")]
        {
            added.chromium.iter().filter(|p| unused.contains(p)).for_each(|p| crate::chromium_view::clear_profile(p, true));
            self.import_leave_chromium();
        }
        for id in &gone {
            self.drop_view(*id);
        }
        self.import_finish(&rec);
        crate::log::event("import", format!("{browser}: undone, {} tabs taken away", gone.len()));
        self.moving.refresh();
        self.dirty = true;
        self.reload_config();
        self.switch_space(self.state.active_space);
        self.render();
        self.import_step(&browser, "undone", "");
        if !self.welcome_open {
            self.toast(&format!("Took back everything from {}", moving::title(&browser)));
        }
    }

    pub(super) fn import_keep(&mut self, source: Option<String>) {
        let Some(mut rec) = self.import_named(source, true) else { return self.toast("There's no import to keep") };
        let browser = rec.browser.clone();
        if self.moving.job.as_ref().is_some_and(|j| j.browser == browser) {
            return self.toast("The import isn't finished yet");
        }
        if !self.syncs() {
            return self.import_keep_now(rec);
        }
        rec.keep = true;
        if let Err(e) = rec.save() {
            crate::log::line("import", format!("couldn't note that the import from {browser} is kept: {e:#}"));
            return self.toast(&format!("Couldn't keep it: {e:#}"));
        }
        self.moving.refresh();
        self.import_step(&browser, "done", "");
        self.start_sync();
    }

    /// The other devices' changes are in: imports that wait to be kept are kept now, and go along with the next sync.
    pub(super) fn import_synced(&mut self) {
        let waiting: Vec<String> = self.moving.held.iter().filter(|h| h.2).map(|h| h.0.clone()).collect();
        for rec in waiting.iter().filter(|b| self.moving.job.as_ref().is_none_or(|j| j.browser != **b)).filter_map(|b| moving::record(b)).collect::<Vec<_>>() {
            self.import_keep_now(rec);
            self.resync = true;
        }
    }

    fn import_keep_now(&mut self, mut rec: Record) {
        let browser = rec.browser.clone();
        if !rec.overlay.is_empty() {
            if let Err(e) = settle(&mut rec, self.syncs()) {
                crate::log::line("import", format!("couldn't write the spaces to config.yaml: {e:#}"));
                return self.toast(&format!("Couldn't keep it: {e:#}"));
            }
        }
        let added = std::mem::take(&mut rec.added);
        (rec.held, rec.keep) = (false, false);
        rec.unfinished.release.extend(added.logins.iter().cloned());
        if let Err(e) = rec.save() {
            crate::log::line("import", format!("couldn't save that the import from {browser} is kept: {e:#}"));
            return self.toast(&format!("Couldn't keep it: {e:#}"));
        }
        let order: Vec<String> = self.state.spaces.iter().map(|s| s.name.clone()).collect();
        for mut o in moving::others(&browser) {
            if moving::kept(&added, &mut o, &order) {
                if let Err(e) = o.save() {
                    crate::log::line("import", format!("couldn't note in the import from {} what is kept: {e:#}", o.browser));
                }
            }
        }
        self.state.release(&added.spaces, &added.tabs.keys().chain(&added.folders).copied().collect());
        self.import_finish(&rec);
        crate::log::event("import", format!("{browser}: kept"));
        self.moving.refresh();
        self.save();
        self.reload_config();
        self.import_step(&browser, "done", "");
    }

    /// Now and then: an import nobody undid for a day is kept.
    pub(super) fn import_tick(&mut self) {
        self.import_waited_enough();
        // Looked at what would come over, and went away.
        self.moving.key.take_if(|k| self.moving.job.is_none() && now().saturating_sub(k.2) > KEY_SECONDS);
        #[cfg(target_os = "macos")]
        if self.moving.leaving {
            self.import_leave_chromium();
        }
        // One that waits for a sync isn't due again, unless sync was turned off since.
        let ready = |at: u64, keep: bool| if keep { !self.syncs() } else { now().saturating_sub(at) > HELD_SECONDS };
        let due = self.moving.held.iter().find(|(b, at, keep)| ready(*at, *keep) && self.moving.job.as_ref().is_none_or(|j| j.browser != *b)).map(|h| h.0.clone());
        if let Some(b) = due {
            self.import_keep(Some(b));
        }
        // Spaces of an import whose record is gone would otherwise never reach the person's other devices.
        if self.moving.held.is_empty() && self.moving.job.is_none() && !(self.state.held_spaces.is_empty() && self.state.held_tabs.is_empty()) {
            let names: Vec<String> = self.state.held_spaces.iter().cloned().collect();
            let tabs = self.state.held_tabs.clone();
            self.state.release(&names, &tabs);
            self.dirty = true;
        }
    }

    /// Signs Chromium out of what an undone import brought there, as far as a page of the profile is open.
    #[cfg(target_os = "macos")]
    fn import_leave_chromium(&self) {
        for r in moving::records() {
            for (profile, sites) in r.unfinished.chromium {
                let (p, browser, name) = (self.proxy.clone(), r.browser.clone(), profile.clone());
                crate::chromium_view::forget_sites(&profile, sites, move || send(&p, UserEvent::Moving(Event::Finished { browser, done: Done::Chromium(name) })));
            }
        }
    }

    /// Chromium shows a page in this profile for the first time since an import: the sign-ins go along, once. True when the
    /// page waits for them (Chromium only takes cookies reliably before a page loads).
    #[cfg(target_os = "macos")]
    pub(super) fn bring_sign_ins_to_chromium(&mut self, tab: crate::command::TabId, profile: &str) -> bool {
        if !self.moving.to_chromium.remove(profile) || !self.config.pages.bring_logins_to_chromium {
            return false;
        }
        for mut r in moving::records() {
            if r.to_chromium.remove(profile) {
                if r.held {
                    r.added.chromium.insert(profile.to_string());
                }
                if let Err(e) = r.save() {
                    crate::log::line("import", format!("couldn't note Chromium's sign-ins: {e:#}"));
                }
            }
        }
        let p = self.proxy.clone();
        platform::cookies_for_chromium(profile, move |cookies| {
            crate::log::line("import", format!("{} cookies to bring to Chromium", cookies.len()));
            send(&p, UserEvent::Chromium(super::chromium_ui::Event::Imported(tab, cookies)));
        });
        true
    }

    /// The last step, only when the person asks: their agent takes on what Valerie couldn't move.
    fn import_agent(&mut self, browser: &str) {
        let Some(rec) = moving::record(browser).filter(|r| !r.receipt.undone && self.config.import.agent_help && self.config.chats.enabled) else { return };
        let exe = std::env::current_exe().unwrap_or_else(|_| PathBuf::from("valerie"));
        let files = files_of(browser);
        let mut c = crate::ai::Chat::new(&self.config.agent_for("chat").0);
        c.title = format!("Finish moving from {}", moving::title(browser));
        c.brief = crate::ai::import_finish_brief(&rec, &files, &moving::receipt_path(browser), &exe);
        let id = c.id.clone();
        self.chats.insert(0, c);
        snapshot_config(&format!("Finish moving from {}", moving::title(browser)));
        self.welcome_chat = Some(id.clone());
        self.active_chat = Some(id.clone());
        self.ensure_chat_view();
        self.welcome_pane = true;
        self.layout();
        self.send_chat(Some(id), format!("Finish what didn't come over from {}.", moving::title(browser)), None, vec![]);
    }

    /// What the card's buttons say.
    pub(super) fn import_message(&mut self, m: &Value) {
        let Some(browser) = m["source"].as_str().filter(|b| moves(b)).map(str::to_string) else { return };
        match m["do"].as_str().unwrap_or("") {
            "bring" => {
                let choices = serde_json::from_value(m["choices"].clone()).unwrap_or_default();
                self.import_start(&browser, choices, false);
            }
            "look" => self.import_start(&browser, Choices::default(), true),
            "unlock" => self.import_unlock(&browser, None),
            "file" if self.moving.job.is_some() => self.toast("An import is already running"),
            "file" => {
                // Tests of the whole app have the file beside their made-up ones.
                let test = moving::test_folder("safari").map(|f| f.join("Passwords.csv")).filter(|f| f.is_file());
                let mut files = test.map_or_else(|| platform::pick_files("Choose the file with your exported passwords"), |f| vec![f]);
                match (files.len(), files.pop()) {
                    (1, file) => self.import_unlock(&browser, file),
                    (0, _) => {}
                    _ => self.toast("Choose one file at a time"),
                }
            }
            "undo" => self.import_undo(Some(browser)),
            "keep" => self.import_keep(Some(browser)),
            "agent" => self.import_agent(&browser),
            _ => {}
        }
    }
}
