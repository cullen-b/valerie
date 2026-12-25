//! What agents ask you (ask_user) on your iPhone too, for when you're away from the computer. A request goes through your
//! own iCloud, sealed with the sync key, so only your devices can read it; the phone shows it, you sign in or pick there, and
//! its answer (for a sign-in with that site's cookies) comes back the same way. So does what agents are working on now
//! (mobile.agents_at_work), and pictures of such a tab while you watch it there.
//!
//! iCloud needs a permission that macOS checks when an app opens, and it refuses to open one whose profile doesn't fit. So a
//! small app inside Valerie.app does it (mac/phone-helper): refused, it takes only this feature with it.
use crate::platform::Cookie;
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::io::{BufRead, Write};
use std::path::PathBuf;
use std::sync::mpsc::{Receiver, Sender};

/// Nobody has typed, clicked or scrolled for this many seconds: you're away (mcp.ask_on_phone: away).
pub const AWAY_SECONDS: f64 = 60.0;
/// The phone doesn't show one older than this: its agent is long gone (this computer went to sleep, say).
const LASTS: u64 = 24 * 3600;

/// One request, as the phone reads it (ValerieCore/AgentAsks.swift).
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Ask {
    pub id: String,
    pub at: u64,
    pub until: u64,
    /// This computer's name.
    pub from: String,
    pub who: String,
    pub note: String,
    pub choices: Vec<String>,
    pub url: String,
    pub title: String,
    pub profile: String,
}

/// What came back.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Answer {
    /// The request it's for, inside the seal: an old answer can't be passed off as another one's.
    pub id: String,
    pub done: bool,
    pub choice: Option<String>,
    pub note: String,
    pub from: String,
    /// Where the page was on the phone in the end.
    pub url: String,
    pub cookies: Vec<Cookie>,
}

/// What agents do on this computer now, for the phone's start page.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Work {
    /// This computer's ID.
    pub id: String,
    pub from: String,
    pub at: u64,
    /// The phone doesn't show it any longer than this, in case the computer goes to sleep.
    pub until: u64,
    pub tabs: Vec<WorkTab>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct WorkTab {
    pub tab: u64,
    pub who: String,
    pub title: String,
    pub url: String,
}

/// The phone has such a tab open to watch.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Watch {
    /// The computer it's for.
    pub id: String,
    pub tab: u64,
    pub until: u64,
}

/// What that tab looks like.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Picture {
    pub id: String,
    pub tab: u64,
    pub at: u64,
    pub title: String,
    pub url: String,
    /// Base64.
    pub jpeg: String,
}

/// How long the phone believes what it was told last, and how often it's told again.
pub const WORK_LASTS: u64 = 180;
pub const WORK_AGAIN: u64 = 80;
/// An agent goes from page to page; the phone hears of it this often at most.
pub const WORK_PAUSE: u64 = 8;

/// What the phone sent.
pub enum Heard {
    Answer(Answer),
    Watch(Watch),
}

impl Ask {
    pub fn new(now: u64) -> Ask {
        Ask { id: crate::mcp::random_hex(), at: now, until: now + LASTS, ..Default::default() }
    }
}

impl Answer {
    /// Only the cookies of the site that was asked about, and none that have expired.
    pub fn cookies_for(&self, base: &str, now: f64) -> Vec<Cookie> {
        let of_site = |d: &str| d == base || d.ends_with(&format!(".{base}"));
        self.cookies.iter().filter(|c| of_site(c.domain.trim_start_matches('.')) && (c.expires == 0.0 || c.expires > now)).cloned().collect()
    }
}

#[derive(Serialize)]
struct Line<'a> {
    op: &'a str,
    id: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    data: Option<String>,
}

#[derive(Deserialize)]
struct Said {
    event: String,
    id: String,
    data: Option<String>,
    error: Option<String>,
}

enum Job {
    Ask(Box<Ask>),
    Withdraw(String),
    /// Keep this under that name, or (None) take it away. Only these names reach iCloud in the clear.
    Put(String, Option<Vec<u8>>),
    /// The helper said something, or (None) ended.
    Said(Option<Said>),
}

/// The way to the phone. One thread does the work, so nothing here makes Valerie wait.
pub struct Post {
    jobs: Sender<Job>,
}

pub(crate) fn helper() -> Option<PathBuf> {
    let p = match std::env::var_os("VALERIE_PHONE_HELPER") {
        Some(p) => PathBuf::from(p),
        None => std::env::current_exe().ok()?.parent()?.parent()?.join("Helpers/ValeriePhone.app/Contents/MacOS/valerie-phone"),
    };
    p.is_file().then_some(p)
}

fn sync_key() -> Option<crate::crypt::Key> {
    crate::crypt::read_key_file(&crate::config::config_dir()).and_then(|kf| crate::crypt::stored_key(&kf))
}

impl Post {
    /// `heard` gets what the phone sends, on another thread.
    pub fn new(heard: impl Fn(Heard) + Send + 'static) -> Post {
        let (jobs, rx) = std::sync::mpsc::channel();
        let back = jobs.clone();
        std::thread::spawn(move || work(rx, back, helper, sync_key, heard));
        Post { jobs }
    }

    pub fn ask(&self, a: Ask) {
        let _ = self.jobs.send(Job::Ask(Box::new(a)));
    }

    pub fn withdraw(&self, id: String) {
        let _ = self.jobs.send(Job::Withdraw(id));
    }

    /// None: nobody works any more.
    pub fn work(&self, id: &str, w: Option<&Work>) {
        self.put(format!("work-{id}"), w.map(serde_json::to_vec));
    }

    pub fn picture(&self, id: &str, p: Option<&Picture>) {
        self.put(format!("picture-{id}"), p.map(serde_json::to_vec));
    }

    fn put(&self, name: String, words: Option<serde_json::Result<Vec<u8>>>) {
        if let Ok(words) = words.transpose() {
            let _ = self.jobs.send(Job::Put(name, words));
        }
    }
}

struct Running {
    child: std::process::Child,
    input: std::process::ChildStdin,
}

impl Running {
    fn start(path: PathBuf, back: Sender<Job>) -> std::io::Result<Running> {
        use std::process::Stdio;
        let mut child = crate::platform::command(path).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn()?;
        let (Some(input), Some(out)) = (child.stdin.take(), child.stdout.take()) else { return Err(std::io::ErrorKind::BrokenPipe.into()) };
        std::thread::spawn(move || {
            for l in std::io::BufReader::new(out).lines().map_while(Result::ok) {
                if let Ok(s) = serde_json::from_str(&l) {
                    let _ = back.send(Job::Said(Some(s)));
                }
            }
            let _ = back.send(Job::Said(None));
        });
        Ok(Running { child, input })
    }

    fn put(&mut self, l: &Line) -> std::io::Result<()> {
        writeln!(self.input, "{}", serde_json::to_string(l)?)?;
        self.input.flush()
    }
}

/// What the phone sealed.
fn read<T: serde::de::DeserializeOwned>(data: Option<String>, key: &impl Fn() -> Option<crate::crypt::Key>) -> Option<T> {
    let sealed = crate::mcp::unbase64(&data?)?;
    serde_json::from_slice(&crate::crypt::open(&key()?, &sealed).ok()?).ok()
}

fn work(rx: Receiver<Job>, back: Sender<Job>, helper: impl Fn() -> Option<PathBuf>, key: impl Fn() -> Option<crate::crypt::Key>, heard: impl Fn(Heard)) {
    let mut running: Option<Running> = None;
    let mut open: HashSet<String> = HashSet::new();
    let mut told = HashSet::new();
    // Each reason once per launch: agents may ask all day.
    let mut say_once = |why: String| {
        if told.insert(why.clone()) {
            crate::log::line("phone-asks", why);
        }
    };
    while let Ok(job) = rx.recv() {
        match job {
            Job::Put(name, None) => {
                if let Some(r) = running.as_mut() {
                    let _ = r.put(&Line { op: "remove", id: &name, data: None });
                }
            }
            Job::Ask(_) | Job::Put(_, Some(_)) => {
                let Some(k) = key() else {
                    say_once("not asked on the phone: that needs sync with a passphrase".into());
                    continue;
                };
                if running.is_none() {
                    let Some(path) = helper() else {
                        say_once("not asked on the phone: this copy of Valerie came without its iCloud helper".into());
                        continue;
                    };
                    match Running::start(path, back.clone()) {
                        Ok(r) => running = Some(r),
                        Err(e) => {
                            say_once(format!("the iCloud helper didn't start: {e}"));
                            continue;
                        }
                    }
                }
                let sealed = |plain: &[u8]| Some(crate::mcp::base64(&crate::crypt::seal(&k, plain)));
                let Some(r) = running.as_mut() else { continue };
                match job {
                    Job::Ask(a) => {
                        let Ok(plain) = serde_json::to_vec(&a) else { continue };
                        if r.put(&Line { op: "ask", id: &a.id, data: sealed(&plain) }).is_ok() {
                            open.insert(a.id);
                        }
                    }
                    Job::Put(name, Some(plain)) => {
                        let _ = r.put(&Line { op: "put", id: &name, data: sealed(&plain) });
                    }
                    _ => {}
                }
            }
            Job::Withdraw(id) => {
                if open.remove(&id) {
                    if let Some(r) = running.as_mut() {
                        let _ = r.put(&Line { op: "withdraw", id: &id, data: None });
                    }
                }
            }
            Job::Said(Some(s)) => match s.event.as_str() {
                "sent" => crate::log::line("phone-asks", format!("asked on the phone ({})", s.id)),
                "answer" => {
                    if !open.remove(&s.id) {
                        continue;
                    }
                    match read::<Answer>(s.data, &key).filter(|a| a.id == s.id) {
                        Some(a) => heard(Heard::Answer(a)),
                        None => crate::log::line("phone-asks", format!("couldn't read the phone's answer ({})", s.id)),
                    }
                }
                "watch" => {
                    if let Some(w) = read::<Watch>(s.data, &key).filter(|w| w.id == s.id) {
                        heard(Heard::Watch(w));
                    }
                }
                "unsaved" => say_once(format!("couldn't show the phone what agents work on: {}", s.error.unwrap_or_default())),
                _ => {
                    open.remove(&s.id);
                    crate::log::line("phone-asks", format!("couldn't ask on the phone: {}", s.error.unwrap_or_default()));
                }
            },
            Job::Said(None) => {
                if let Some(mut r) = running.take() {
                    let end = r.child.wait().map(|s| s.to_string()).unwrap_or_default();
                    crate::log::line("phone-asks", format!("the iCloud helper ended ({end})"));
                }
                open.clear();
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cookie(domain: &str, expires: f64) -> Cookie {
        Cookie { domain: domain.into(), name: "sid".into(), path: "/".into(), value: "v".into(), expires, secure: true, http_only: true, ..Default::default() }
    }

    #[test]
    fn only_the_sites_own_cookies_come_over() {
        let a = Answer {
            cookies: vec![cookie(".example.com", 0.0), cookie("login.example.com", 500.0), cookie("example.com", 50.0), cookie("notexample.com", 0.0), cookie("example.com.evil.net", 0.0)],
            ..Default::default()
        };
        let got: Vec<String> = a.cookies_for("example.com", 100.0).into_iter().map(|c| c.domain).collect();
        assert_eq!(got, [".example.com", "login.example.com"]);
    }

    /// A stand-in helper keeps the first request and gives the answers that the test wrote to a file.
    #[cfg(unix)]
    #[test]
    fn a_request_goes_out_sealed_and_its_answer_comes_back() {
        use std::os::unix::fs::PermissionsExt;
        let dir = std::env::temp_dir().join(format!("valerie-phone-asks-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let (script, seen, reply) = (dir.join("helper"), dir.join("seen"), dir.join("reply"));
        let sh = format!("#!/bin/sh\nread -r a; read -r b; printf '%s' \"$a\" > '{}'; cat '{}'; cat > /dev/null\n", seen.display(), reply.display());
        std::fs::write(&script, sh).unwrap();
        std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o755)).unwrap();
        let key = [7u8; 32];
        let line = |id: &str, a: &Answer| {
            let sealed = crate::crypt::seal(&key, &serde_json::to_vec(a).unwrap());
            format!("{}\n", serde_json::json!({ "event": "answer", "id": id, "data": crate::mcp::base64(&sealed) }))
        };
        // The first answer was made for another request and is passed off as this one's.
        let old = Answer { id: "old".into(), done: true, ..Default::default() };
        let mine = Answer { id: "b2".into(), done: true, cookies: vec![cookie("a.com", 0.0)], ..Default::default() };
        std::fs::write(&reply, line("b1", &old) + &line("b2", &mine)).unwrap();
        let (tx, rx) = std::sync::mpsc::channel();
        let (answers, got) = std::sync::mpsc::channel();
        let back = tx.clone();
        std::thread::spawn(move || work(rx, back, move || Some(script.clone()), move || Some(key), move |h| if let Heard::Answer(a) = h { answers.send(a).unwrap() }));
        for id in ["b1", "b2"] {
            tx.send(Job::Ask(Box::new(Ask { id: id.into(), note: "Please sign in to the secret site".into(), ..Default::default() }))).unwrap();
        }
        assert_eq!(got.recv_timeout(std::time::Duration::from_secs(20)).unwrap(), mine);
        assert!(got.recv_timeout(std::time::Duration::from_millis(300)).is_err());
        let said = std::fs::read_to_string(&seen).unwrap();
        assert!(said.contains("\"op\":\"ask\"") && !said.contains("secret"), "{said}");
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// The phone's app reads these very names (ValerieCore/AgentAsks.swift).
    #[test]
    fn work_reads_the_same_on_both_sides() {
        let w = Work { id: "m1".into(), from: "Mac".into(), at: 1, until: 2, tabs: vec![WorkTab { tab: 7, who: "Codex".into(), title: "T".into(), url: "https://a.com/".into() }] };
        let j = serde_json::json!({ "id": "m1", "from": "Mac", "at": 1, "until": 2, "tabs": [{ "tab": 7, "who": "Codex", "title": "T", "url": "https://a.com/" }] });
        assert_eq!(serde_json::to_value(&w).unwrap(), j);
        assert_eq!(serde_json::from_str::<Watch>(r#"{"id":"m1","tab":7,"until":9}"#).unwrap(), Watch { id: "m1".into(), tab: 7, until: 9 });
    }
}
