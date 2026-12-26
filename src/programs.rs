//! The programs outside Valerie that use it (Claude Code, Codex, a script): who is calling, what you allow each one, what
//! they're doing now, and stopping them. `mcp.rs` asks here before it runs a tool for one; the app draws from it.
//!
//! What stands in the way of an agent that would rather not ask, and what doesn't:
//! - A name is a label that the caller gives itself, not proof. The proof is the token, which every program that runs as you
//!   can read from the data folder (as it can your files), so this keeps honest programs to what you said and is no wall
//!   against malware on this computer. A program on another machine has a token of its own (remote.rs) and can't claim
//!   to be from here.
//! - `valerie call`, `open`, `read`, `script`, `screenshot`, run_script's steps and the Firecrawl API all pass the same check.
//! - Saying "I'm a Valerie chat" takes a key that exists only in memory and in the agents that Valerie started.
//! - The settings that this check reads ask you before an agent's set_setting changes them, its commands are closed to agents,
//!   and page tools refuse the Agents page, where you change it by hand.
//! - Left open on purpose: an agent with a shell can edit Valerie's files; plugins and tasks were let in by you, by
//!   other questions; and open_link only does what the system's own `open` does.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

/// What you let a program do.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Access {
    Allow,
    ReadOnly,
    Refuse,
}

impl Access {
    pub fn from_word(w: &str) -> Option<Self> {
        match w.trim().to_lowercase().replace(['-', ' '], "_").as_str() {
            "allow" => Some(Self::Allow),
            "read_only" | "read" => Some(Self::ReadOnly),
            "refuse" => Some(Self::Refuse),
            _ => None,
        }
    }

    pub fn word(self) -> &'static str {
        match self {
            Self::Allow => "allow",
            Self::ReadOnly => "read_only",
            Self::Refuse => "refuse",
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Entry {
    /// None: not decided (it only has a space chosen, say).
    pub access: Option<Access>,
    /// You pressed Stop: refused until you let it back in, whatever its access.
    pub stopped: bool,
    /// Which logins its own tabs use: "" (mcp.agent_space), a space's name, or "clean".
    pub space: String,
    /// The other machine it runs on, "" for this one.
    pub machine: String,
    pub first: u64,
    pub last: u64,
    /// How it got its access, in words.
    pub why: String,
}

#[derive(Debug, Default, Serialize, Deserialize)]
#[serde(default)]
struct Store {
    /// Valerie was already in use here before it asked about programs: new ones carry on without a question, until
    /// you set mcp.new_programs or press "Ask from now on".
    existing: bool,
    /// "Stop All Agents": every outside program is refused.
    paused: bool,
    programs: BTreeMap<String, Entry>,
}

static STORE: Mutex<Option<Store>> = Mutex::new(None);
/// mcp.new_programs, whether you set it yourself, and mcp.agent_space.
static RULES: Mutex<(String, bool, String)> = Mutex::new((String::new(), false, String::new()));

fn path() -> PathBuf {
    crate::config::data_dir().join("programs.json")
}

fn store() -> MutexGuard<'static, Option<Store>> {
    let mut s = STORE.lock().unwrap_or_else(|e| e.into_inner());
    if s.is_none() {
        // A file that can't be read counts as empty: programs are asked about again rather than let in.
        *s = Some(std::fs::read_to_string(path()).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default());
    }
    s
}

fn save(s: &Store) {
    let (file, tmp) = (path(), path().with_extension("tmp"));
    let done = serde_json::to_string_pretty(s).map_err(std::io::Error::from).and_then(|t| std::fs::write(&tmp, t)).and_then(|()| {
        #[cfg(unix)]
        std::fs::set_permissions(&tmp, std::os::unix::fs::PermissionsExt::from_mode(0o600))?;
        std::fs::rename(&tmp, &file)
    });
    if let Err(e) = done {
        crate::log::line("programs", format!("couldn't save {}: {e}", file.display()));
    }
}

/// Whether Valerie was in use here before it asked about programs: it kept a session and gave out its token, and has
/// never written its list of programs.
fn was_in_use(asked_before: bool, session_exists: bool, token_exists: bool) -> bool {
    !asked_before && session_exists && token_exists
}

/// At launch, before anything answers agents and before this run saves its session.
pub fn start() {
    let data = crate::config::data_dir();
    let there = |f: &str| data.join(f).exists();
    // Without this, a list that got lost would look like a Valerie from before there was one, and let everybody in.
    const ASKS: &str = "asks-about-programs";
    let (listed, asks) = (there("programs.json"), there(ASKS));
    let _ = std::fs::create_dir_all(&data);
    if !asks {
        if let Err(e) = std::fs::write(data.join(ASKS), "Valerie asks about programs here, also if programs.json is gone.\n") {
            crate::log::line("programs", format!("couldn't write {ASKS}: {e}"));
        }
    }
    if listed {
        return;
    }
    let existing = was_in_use(asks, there("state.json"), there("mcp-token"));
    if asks {
        crate::log::line("programs", "the list of programs was gone, so each one is asked about again");
    }
    let new = Store { existing, ..Store::default() };
    save(&new);
    *STORE.lock().unwrap_or_else(|e| e.into_inner()) = Some(new);
    if existing {
        crate::log::line("programs", "AI programs could use this Valerie before it asked about them, so they carry on without a question");
    }
}

/// The settings this goes by, at launch and whenever they change.
pub fn configure(c: &crate::config::McpConfig) {
    let set = [crate::config::config_path(), crate::config::this_mac_path()].iter().any(|f| {
        let text = std::fs::read_to_string(f).unwrap_or_default();
        serde_yaml::from_str::<serde_yaml::Value>(&text).ok().and_then(|v| v.get("mcp")?.get("new_programs").cloned()).is_some()
    });
    *RULES.lock().unwrap_or_else(|e| e.into_inner()) = (c.new_programs.clone(), set, c.agent_space.clone());
}

/// What a program that you haven't decided about gets; None asks you. One on another machine never gets in unasked.
fn for_new(setting: &str, set_by_you: bool, existing: bool, elsewhere: bool) -> Option<Access> {
    let rule = if existing && !set_by_you && !elsewhere { Some(Access::Allow) } else { Access::from_word(setting) };
    rule.filter(|r| !elsewhere || *r == Access::Refuse)
}

#[derive(Debug, PartialEq)]
pub enum Verdict {
    Go,
    Ask,
    No(String),
}

const WHERE: &str = "Don't try another way in: tell the user, who can change it on the Agents page (\"Agents\" in Valerie's command bar).";

fn decide(name: &str, e: Option<&Entry>, paused: bool, new: Option<Access>, looking: bool) -> Verdict {
    if paused || e.is_some_and(|e| e.stopped) {
        let who = if paused { "all agents".to_string() } else { name.to_string() };
        return Verdict::No(format!("The user stopped {who} in Valerie, so nothing more runs until they allow it again. {WHERE}"));
    }
    match e.and_then(|e| e.access).or(new) {
        None => Verdict::Ask,
        Some(Access::Allow) => Verdict::Go,
        Some(Access::ReadOnly) if looking => Verdict::Go,
        Some(Access::ReadOnly) => Verdict::No(format!("The user lets {name} only read in Valerie: tabs, pages, web_search and fetch_page work, and nothing that changes or presses anything. {WHERE}")),
        Some(Access::Refuse) => Verdict::No(format!("The user doesn't let {name} use Valerie. {WHERE}")),
    }
}

/// May `name` run a tool now (`looking`: one that only reads)? A program let in by the rule for new ones is written
/// down, so changing that rule later doesn't lock out one that works already.
pub fn standing(name: &str, machine: &str, looking: bool) -> Verdict {
    let (setting, set, _) = RULES.lock().unwrap_or_else(|e| e.into_inner()).clone();
    let mut all = store();
    let Some(s) = all.as_mut() else { return Verdict::Ask };
    let new = for_new(&setting, set, s.existing, !machine.is_empty());
    let verdict = decide(name, s.programs.get(name), s.paused, new, looking);
    if verdict == Verdict::Go {
        let now = crate::state::now();
        let e = s.programs.entry(name.to_string()).or_default();
        let (fresh, stale) = (e.access.is_none(), now.saturating_sub(e.last) > 3600);
        if fresh {
            e.access = new;
            e.first = now;
            e.machine = machine.to_string();
            e.why = if s.existing && !set { "It could use Valerie before Valerie asked about programs" } else { "mcp.new_programs lets new programs in" }.into();
        }
        e.last = now;
        if fresh || stale {
            save(s);
        }
    }
    verdict
}

/// The space chosen for a program's own tabs: its own, else mcp.agent_space ("" = the one you're in).
pub fn space_of(name: &str) -> String {
    let own = store().as_ref().and_then(|s| s.programs.get(name)).map(|e| e.space.clone()).unwrap_or_default();
    if own.is_empty() { RULES.lock().unwrap_or_else(|e| e.into_inner()).2.trim().to_string() } else { own }
}

/// Change one program's entry (made if new), and keep it.
fn change(name: &str, f: impl FnOnce(&mut Entry)) {
    let mut all = store();
    if let Some(s) = all.as_mut() {
        f(s.programs.entry(name.to_string()).or_default());
        save(s);
    }
}

/// Your answer about a program. Letting it do something also takes it off the stopped list.
pub fn set_access(name: &str, access: Access) {
    let machine = asked_from(name);
    change(name, |e| {
        e.access = Some(access);
        e.stopped = e.stopped && access == Access::Refuse;
        e.why = "You chose this".into();
        if e.first == 0 {
            e.first = crate::state::now();
        }
        if let Some(m) = machine {
            e.machine = m;
        }
    });
    if access != Access::Allow {
        end_calls(|n| n == name);
    }
    ASKS.lock().unwrap_or_else(|e| e.into_inner()).retain(|a| a.name != name);
    crate::log::line("programs", format!("{name}: you chose {}", access.word()));
}

pub fn set_space(name: &str, space: &str) {
    change(name, |e| e.space = space.trim().to_string());
    crate::log::line("programs", format!("{name}: its own tabs use {}", if space.is_empty() { "mcp.agent_space" } else { space }));
}

/// Forget a program: the next time it calls, it's new.
pub fn forget(name: &str) -> bool {
    let mut all = store();
    let Some(s) = all.as_mut() else { return false };
    let had = s.programs.remove(name).is_some();
    // One that was there before the question existed would come straight back in.
    if had && s.existing && !RULES.lock().unwrap_or_else(|e| e.into_inner()).1 {
        s.programs.insert(name.to_string(), Entry { access: Some(Access::Refuse), first: crate::state::now(), why: "You took it off the list, and new programs aren't asked about here".into(), ..Entry::default() });
    }
    save(s);
    had
}

/// Forget every program of another machine that was removed.
pub fn forget_machine(machine: &str) {
    let mut gone = Vec::new();
    if let Some(s) = store().as_mut() {
        s.programs.retain(|n, e| e.machine != machine || { gone.push(n.clone()); false });
        save(s);
    }
    end_calls(|n| gone.iter().any(|g| g == n));
}

/// End the calls that these programs have running.
fn end_calls(whose: impl Fn(&str) -> bool) {
    RUNNING.lock().unwrap_or_else(|e| e.into_inner()).iter().filter(|(n, _)| whose(n)).for_each(|(_, f)| f.store(true, Ordering::Relaxed));
}

pub fn ask_from_now_on() {
    if let Some(s) = store().as_mut() {
        s.existing = false;
        save(s);
    }
}

/// Stop one program (or with None, all of them): its calls end now, and further ones are refused until you allow it again.
pub fn stop(name: Option<&str>) {
    match name {
        Some(n) => change(n, |e| e.stopped = true),
        None => {
            if let Some(s) = store().as_mut() {
                s.paused = true;
                save(s);
            }
        }
    }
    end_calls(|n| name.is_none_or(|x| x == n));
    WORK.lock().unwrap_or_else(|e| e.into_inner()).retain(|n, _| name.is_some_and(|x| x != n));
    ASKS.lock().unwrap_or_else(|e| e.into_inner()).retain(|a| name.is_some_and(|x| x != a.name));
    crate::log::line("programs", format!("you stopped {}", name.unwrap_or("all agents")));
}

/// Let a stopped program (None: everything that "Stop All Agents" stopped) carry on with the access it had.
pub fn allow_again(name: Option<&str>) {
    match name {
        Some(n) => change(n, |e| e.stopped = false),
        None => {
            if let Some(s) = store().as_mut() {
                s.paused = false;
                save(s);
            }
        }
    }
    crate::log::line("programs", format!("you let {} carry on", name.unwrap_or("agents")));
}

/// Whether the user stopped this program, or all of them.
pub fn stopped(name: &str) -> bool {
    store().as_ref().is_some_and(|s| s.paused || s.programs.get(name).is_some_and(|e| e.stopped))
}

pub fn paused() -> bool {
    store().as_ref().is_some_and(|s| s.paused)
}

/// Whether new programs on this computer get in unasked because they always could.
pub fn existing_unasked() -> bool {
    let set = RULES.lock().unwrap_or_else(|e| e.into_inner()).1;
    !set && store().as_ref().is_some_and(|s| s.existing)
}

/// Every program Valerie knows, the most recently active first.
pub fn list() -> Vec<(String, Entry)> {
    let mut out: Vec<(String, Entry)> = store().as_ref().map(|s| s.programs.iter().map(|(n, e)| (n.clone(), e.clone())).collect()).unwrap_or_default();
    out.sort_by(|a, b| b.1.last.cmp(&a.1.last).then(a.0.cmp(&b.0)));
    out
}

// ---------------------------------------------------------------- questions waiting for you

#[derive(Clone, Debug)]
pub struct Ask {
    pub name: String,
    pub machine: String,
    /// The first tool it wanted.
    pub tool: String,
    pub since: Instant,
}

static ASKS: Mutex<Vec<Ask>> = Mutex::new(Vec::new());
/// More questions than this at once would be a program making up names.
const MOST_ASKS: usize = 5;
/// A question nobody answered goes away after this long; the program's next call asks again.
const ASK_LASTS: Duration = Duration::from_secs(1800);

/// Put the question to you unless it's there already. Ok(true): it's new, so the app should show it.
pub fn ask(name: &str, machine: &str, tool: &str) -> Result<bool, String> {
    let mut asks = ASKS.lock().unwrap_or_else(|e| e.into_inner());
    if asks.iter().any(|a| a.name == name) {
        return Ok(false);
    }
    if asks.len() >= MOST_ASKS {
        return Err(format!("Valerie is already asking the user about {MOST_ASKS} other programs. Try again once they've answered."));
    }
    asks.push(Ask { name: name.into(), machine: machine.into(), tool: tool.into(), since: Instant::now() });
    crate::log::line("programs", format!("{name} wants to use Valerie ({tool}): asking you"));
    Ok(true)
}

fn asked_from(name: &str) -> Option<String> {
    ASKS.lock().unwrap_or_else(|e| e.into_inner()).iter().find(|a| a.name == name).map(|a| a.machine.clone())
}

pub fn asks() -> Vec<Ask> {
    ASKS.lock().unwrap_or_else(|e| e.into_inner()).clone()
}

/// Drop questions that have waited too long; true when one went.
pub fn drop_old_asks() -> bool {
    let mut asks = ASKS.lock().unwrap_or_else(|e| e.into_inner());
    let before = asks.len();
    asks.retain(|a| a.since.elapsed() < ASK_LASTS);
    asks.len() != before
}

// ---------------------------------------------------------------- who the current thread works for

/// Whose call a thread is answering.
#[derive(Debug, Default)]
pub struct By {
    pub name: String,
    /// One of Valerie's own agents (a chat, a task).
    pub own: bool,
    /// On another machine: kept to web pages.
    pub elsewhere: bool,
    /// The space for its own tabs ("" = the one you're in, "clean", or a name).
    pub space: String,
    /// The site of the tab it last touched, for the log.
    pub site: Mutex<String>,
    /// The `valerie mcp-stdio` process that it calls through on this computer: that ends when the agent does.
    pub bridge: Option<i32>,
}

/// Whether a process on this computer still runs. One that ended but that its parent hasn't collected yet (a zombie) doesn't.
pub fn still_runs(pid: i32) -> bool {
    #[cfg(target_os = "macos")]
    {
        use std::ffi::{c_int, c_void};
        unsafe extern "C" {
            fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buffer: *mut c_void, size: c_int) -> c_int;
        }
        // PROC_PIDTBSDINFO, a struct proc_bsdinfo. Another user's process may not be read, but it's there.
        let mut info = [0u64; 17];
        unsafe { proc_pidinfo(pid, 3, 0, info.as_mut_ptr().cast(), 136) > 0 || std::io::Error::last_os_error().kind() == std::io::ErrorKind::PermissionDenied }
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = pid;
        true
    }
}

thread_local! {
    static ACTING: std::cell::RefCell<Option<Arc<By>>> = const { std::cell::RefCell::new(None) };
}

pub fn acting() -> Option<Arc<By>> {
    ACTING.with(|a| a.borrow().clone())
}

/// While it lives, this thread works for `by`; afterwards for whoever it worked for before.
pub struct Acting(Option<Arc<By>>);

pub fn act_as(by: Option<Arc<By>>) -> Acting {
    Acting(ACTING.with(|a| a.replace(by)))
}

impl Drop for Acting {
    fn drop(&mut self) {
        let before = self.0.take();
        ACTING.with(|a| a.replace(before));
    }
}

// ---------------------------------------------------------------- what's going on now

/// How long after its last call a program still counts as at work: agents think between calls.
const STILL_AT_WORK: Duration = Duration::from_secs(60);

struct Work {
    running: u32,
    last: Instant,
}

static WORK: Mutex<BTreeMap<String, Work>> = Mutex::new(BTreeMap::new());
/// The cancel flags of calls running now, by program.
static RUNNING: Mutex<Vec<(String, Arc<AtomicBool>)>> = Mutex::new(Vec::new());

/// One call of an outside program, for as long as it runs.
pub struct Working {
    name: String,
    flag: Arc<AtomicBool>,
}

impl Working {
    /// `changed` is called when the list of programs at work changes, now or later.
    pub fn begin(name: &str, flag: Arc<AtomicBool>, changed: impl Fn() + Send + 'static) -> Self {
        RUNNING.lock().unwrap_or_else(|e| e.into_inner()).push((name.into(), flag.clone()));
        let mut work = WORK.lock().unwrap_or_else(|e| e.into_inner());
        let first = work.is_empty();
        let new = !work.contains_key(name);
        let w = work.entry(name.into()).or_insert(Work { running: 0, last: Instant::now() });
        w.running += 1;
        w.last = Instant::now();
        drop(work);
        if new {
            changed();
        }
        // One thread watches for programs going quiet, and only while there are any.
        if first {
            std::thread::spawn(move || loop {
                std::thread::sleep(Duration::from_secs(5));
                let mut work = WORK.lock().unwrap_or_else(|e| e.into_inner());
                let before = work.len();
                work.retain(|_, w| w.running > 0 || w.last.elapsed() < STILL_AT_WORK);
                let (went, none) = (work.len() != before, work.is_empty());
                drop(work);
                if went || none {
                    changed();
                }
                if none {
                    return;
                }
            });
        }
        Self { name: name.into(), flag }
    }
}

impl Drop for Working {
    fn drop(&mut self) {
        if let Some(w) = WORK.lock().unwrap_or_else(|e| e.into_inner()).get_mut(&self.name) {
            w.running = w.running.saturating_sub(1);
            w.last = Instant::now();
        }
        RUNNING.lock().unwrap_or_else(|e| e.into_inner()).retain(|(_, f)| !Arc::ptr_eq(f, &self.flag));
    }
}

/// The outside programs using Valerie now.
pub fn at_work() -> Vec<String> {
    WORK.lock().unwrap_or_else(|e| e.into_inner()).keys().cloned().collect()
}

// ---------------------------------------------------------------- which logins

/// Where an agent's own tab opens.
#[derive(Debug, PartialEq)]
pub enum Place {
    /// The space you're in, as Valerie always did.
    Here,
    Space(usize),
    /// A profile of its own (CLEAN_PROFILE), with none of your logins.
    Clean,
}

pub const CLEAN: &str = "clean";
pub const CLEAN_PROFILE: &str = "Agents (clean)";

/// The place for a tab: `chosen` is what you picked for the program, `asked` its own `space` argument. A choice of yours is a
/// limit, so asking for another space's logins is refused; asking for fewer (clean) is always fine.
pub fn place(chosen: &str, asked: Option<&str>, find: impl Fn(&str) -> Option<usize>) -> Result<Place, String> {
    let asked = asked.map(str::trim).filter(|a| !a.is_empty());
    let at = |name: &str, what: &str| -> Result<Place, String> {
        if name == CLEAN { Ok(Place::Clean) } else { find(name).map(Place::Space).ok_or_else(|| format!("there's no space called {name:?}{what}")) }
    };
    match asked {
        Some(CLEAN) => Ok(Place::Clean),
        Some(a) => {
            let there = at(a, "")?;
            if !chosen.is_empty() && at(chosen, " (chosen for agents' own tabs)")? != there {
                return Err(format!("The user keeps your own tabs in {}: leave `space` out.", if chosen == CLEAN { "a clean profile, without their logins".into() } else { format!("the space {chosen:?}") }));
            }
            Ok(there)
        }
        None if chosen.is_empty() => Ok(Place::Here),
        None => at(chosen, " (chosen for agents' own tabs: the user can pick another on the Agents page)"),
    }
}

// ---------------------------------------------------------------- Valerie's own agents

#[derive(Clone, Debug)]
pub struct Own {
    pub chat: String,
    pub access: String,
}

static OWN: Mutex<Vec<(String, Own)>> = Mutex::new(Vec::new());

/// A key for an agent that Valerie starts. It alone says which chat it is and what it may do: whatever else the agent
/// claims about itself is ignored, so a read-only chat can't call itself a full one.
pub fn own_key(chat: &str, access: &str) -> String {
    let key = crate::mcp::random_hex();
    let mut own = OWN.lock().unwrap_or_else(|e| e.into_inner());
    if own.len() >= 1000 {
        own.remove(0);
    }
    own.push((key.clone(), Own { chat: chat.into(), access: access.into() }));
    key
}

/// A script that Valerie ran is over, and its key with it.
pub fn drop_key(key: &str) {
    OWN.lock().unwrap_or_else(|e| e.into_inner()).retain(|(k, _)| k != key);
}

pub fn own(key: &str) -> Option<Own> {
    let own = OWN.lock().unwrap_or_else(|e| e.into_inner());
    own.iter().find(|(k, _)| crate::mcp::same_secret(k, key)).map(|(_, o)| o.clone())
}

// ---------------------------------------------------------------- names

/// Programs people know by name: (what to call it, what it calls itself to MCP servers, its processes, its Mac app).
const KNOWN: &[(&str, &[&str], &[&str], &str)] = &[
    ("Claude Code", &["claude-code", "claude code"], &["claude", "claude-code"], ""),
    ("Claude Desktop", &["claude-ai", "claude desktop"], &[], "Claude"),
    ("Codex", &["codex", "codex-mcp-client", "codex_cli_rs", "codex-cli"], &["codex"], "Codex"),
    ("Cursor", &["cursor", "cursor-vscode", "cursor-agent"], &["cursor-agent"], "Cursor"),
    ("Gemini CLI", &["gemini-cli", "gemini-cli-mcp-client"], &["gemini"], ""),
    ("OpenCode", &["opencode"], &["opencode"], "OpenCode"),
    ("VS Code", &["visual studio code", "vscode"], &[], "Visual Studio Code"),
    ("Copilot CLI", &["copilot", "github-copilot-cli", "copilot-cli"], &["copilot"], ""),
    ("Windsurf", &["windsurf", "windsurf-client"], &[], "Windsurf"),
    ("Cline", &["cline"], &["cline"], ""),
    ("Kiro", &["kiro"], &["kiro-cli"], "Kiro"),
    ("LM Studio", &["lm studio", "lmstudio", "lmstudio-mcp-bridge"], &["lms"], "LM Studio"),
    ("Amp", &["amp", "amp-mcp-client"], &["amp"], ""),
    ("Pi", &["pi"], &["pi"], ""),
    ("Hermes", &["hermes"], &["hermes"], ""),
    ("T3 Code", &["t3-code", "t3code"], &["t3"], "T3 Code"),
];

/// A name as shown and logged: one line of plain letters, short, without the ":" that ends it in the log.
fn tidy(name: &str) -> String {
    let plain: String = name.chars().map(|c| if c.is_alphanumeric() || " .-_+()'’".contains(c) { c } else { ' ' }).collect();
    plain.split_whitespace().collect::<Vec<_>>().join(" ").chars().take(40).collect::<String>().trim().to_string()
}

/// What to call a program from the name it gives itself ("claude-code", "python-httpx/0.27").
fn from_claim(claim: &str) -> Option<(String, bool)> {
    let low = claim.trim().to_lowercase();
    let word = low.split('/').next().unwrap_or("").trim();
    if let Some(k) = KNOWN.iter().find(|k| k.0.to_lowercase() == word || k.1.contains(&word)) {
        return Some((k.0.to_string(), true));
    }
    let shown = tidy(claim.split('/').next().unwrap_or(""));
    (!shown.is_empty()).then_some((shown, false))
}

/// One process above the caller.
#[derive(Debug, Default, Clone)]
pub struct Proc {
    pub exe: String,
    /// Its arguments, the program's own name first (empty where the system won't say).
    pub args: Vec<String>,
}

const RUNS_SCRIPTS: &[&str] = &["node", "bun", "deno", "python", "python3", "ruby", "sh", "bash", "zsh", "fish", "dash", "env"];

impl Proc {
    fn base(p: &str) -> String {
        p.rsplit('/').next().unwrap_or(p).trim_start_matches('-').to_string()
    }

    /// The names it goes by: its program, how it was started, and the script it runs.
    fn names(&self) -> Vec<String> {
        let mut out = vec![Self::base(&self.exe)];
        out.extend(self.args.first().map(|a| Self::base(a)));
        if out.iter().any(|n| RUNS_SCRIPTS.iter().any(|r| n == r || n.starts_with("python3."))) {
            out.extend(self.args.iter().skip(1).find(|a| !a.starts_with('-')).map(|a| Self::base(a)));
        }
        // Claude Code's own program is named after its version.
        if self.exe.contains("/claude/versions/") {
            out.push("claude".into());
        }
        out
    }

    fn app(&self) -> Option<&str> {
        self.exe.split('/').find_map(|part| part.strip_suffix(".app"))
    }

    fn known(&self) -> Option<&'static str> {
        let names = self.names();
        KNOWN.iter().find(|k| names.iter().any(|n| k.2.contains(&n.as_str())) || !k.3.is_empty() && self.app() == Some(k.3)).map(|k| k.0)
    }
}

/// What to call the caller: the name it gives itself if that's one people know, else the nearest program above it that they
/// know, else what it says, else the app it runs in (a terminal), else the process itself.
fn name_from(claim: Option<&str>, above: &[Proc], claude_env: bool) -> String {
    let claimed = claim.and_then(from_claim);
    if let Some((n, true)) = &claimed {
        return n.clone();
    }
    if let Some(n) = above.iter().find_map(Proc::known) {
        return n.into();
    }
    // Started in the background, its parents are gone, but Claude Code marks what it runs.
    if claude_env {
        return "Claude Code".into();
    }
    if let Some((n, _)) = claimed {
        return n;
    }
    // A script by its own name, unless that says nothing: "nightly.py" is easier to judge than "Terminal".
    let script = |p: &Proc| -> Option<String> {
        let runner = ["node", "bun", "deno", "ruby", "python"].iter().any(|r| Proc::base(&p.exe).to_lowercase().starts_with(r));
        let file = p.args.iter().skip(1).find(|a| !a.starts_with('-') && *a != "run").map(|a| Proc::base(a)).filter(|_| runner)?;
        let stem = file.split('.').next().unwrap_or("");
        (file.contains('.') && !["index", "main", "cli", "app", "script", "__main__", "test", "run", "server", ""].contains(&stem)).then(|| tidy(&file))
    };
    if let Some(n) = above.iter().find_map(script) {
        return n;
    }
    // Python runs inside an app of its own on a Mac; what it runs says more.
    if let Some(app) = above.iter().filter_map(Proc::app).find(|a| *a != "Python") {
        return if app == "Valerie" { "Valerie’s terminal".into() } else { tidy(app) };
    }
    if above.iter().any(|p| Proc::base(&p.exe).starts_with("sshd")) {
        return "An SSH session".into();
    }
    let plain = |n: &String| !RUNS_SCRIPTS.contains(&n.to_lowercase().as_str()) && !["launchd", "login", "tmux", "screen", ""].contains(&n.as_str()) && !n.starts_with("python3.");
    above.iter().flat_map(Proc::names).find(plain).map(|n| tidy(&n)).filter(|n| !n.is_empty()).unwrap_or_else(|| "A script".into())
}

/// The programs above this one, nearest first.
#[cfg(target_os = "macos")]
fn above() -> Vec<Proc> {
    use std::ffi::{c_int, c_void};
    unsafe extern "C" {
        fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buffer: *mut c_void, size: c_int) -> c_int;
        fn proc_pidpath(pid: c_int, buffer: *mut c_void, size: u32) -> c_int;
        fn sysctl(name: *mut c_int, len: u32, old: *mut c_void, old_len: *mut usize, new: *mut c_void, new_len: usize) -> c_int;
    }
    // PROC_PIDT_SHORTBSDINFO works for root's processes too (login, in a terminal); its second word is the parent.
    let parent = |pid: c_int| -> c_int {
        let mut info = [0u32; 16];
        let n = unsafe { proc_pidinfo(pid, 13, 0, info.as_mut_ptr().cast(), 64) };
        if n >= 8 { info[1] as c_int } else { 0 }
    };
    let args = |pid: c_int| -> Vec<String> {
        // KERN_PROCARGS2: how many, the program's path, padding, then each argument, all ending in 0.
        let mut len = 0usize;
        let mut name = [1, 49, pid];
        if unsafe { sysctl(name.as_mut_ptr(), 3, std::ptr::null_mut(), &mut len, std::ptr::null_mut(), 0) } != 0 || !(4..1 << 21).contains(&len) {
            return vec![];
        }
        let mut buf = vec![0u8; len];
        if unsafe { sysctl(name.as_mut_ptr(), 3, buf.as_mut_ptr().cast(), &mut len, std::ptr::null_mut(), 0) } != 0 || len < 4 {
            return vec![];
        }
        let count = u32::from_ne_bytes([buf[0], buf[1], buf[2], buf[3]]) as usize;
        let rest = &buf[4..len.min(buf.len())];
        let start = rest.iter().position(|b| *b == 0).unwrap_or(rest.len());
        let start = start + rest[start..].iter().position(|b| *b != 0).unwrap_or(rest.len() - start);
        rest[start..].split(|b| *b == 0).take(count.min(4)).map(|a| String::from_utf8_lossy(a).into_owned()).collect()
    };
    let mut out = Vec::new();
    let mut pid = std::os::unix::process::parent_id() as c_int;
    while pid > 1 && out.len() < 24 {
        let mut buf = [0u8; 4096];
        let n = unsafe { proc_pidpath(pid, buf.as_mut_ptr().cast(), buf.len() as u32) };
        out.push(Proc { exe: String::from_utf8_lossy(&buf[..n.max(0) as usize]).into_owned(), args: args(pid) });
        pid = parent(pid);
    }
    out
}

#[cfg(not(target_os = "macos"))]
fn above() -> Vec<Proc> {
    Vec::new()
}

/// What this process (`valerie call`, `valerie mcp-stdio`) says its caller is called.
static CALLER: Mutex<Option<String>> = Mutex::new(None);

/// The app on the other end of the stdio bridge introduced itself.
pub fn introduced(claim: &str) {
    let name = name_from(Some(claim), &above(), std::env::var_os("CLAUDECODE").is_some());
    *CALLER.lock().unwrap_or_else(|e| e.into_inner()) = Some(name);
}

pub fn caller() -> String {
    let mut c = CALLER.lock().unwrap_or_else(|e| e.into_inner());
    c.get_or_insert_with(|| name_from(None, &above(), std::env::var_os("CLAUDECODE").is_some())).clone()
}

/// The program at the other end of a connection from this computer, by the port it calls from: its process id.
#[cfg(target_os = "macos")]
pub fn at_port(port: u16) -> Option<i32> {
    use std::ffi::{c_int, c_void};
    unsafe extern "C" {
        fn proc_listallpids(buffer: *mut c_void, size: c_int) -> c_int;
        fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buffer: *mut c_void, size: c_int) -> c_int;
        fn proc_pidfdinfo(pid: c_int, fd: c_int, flavor: c_int, buffer: *mut c_void, size: c_int) -> c_int;
    }
    let holds = |pid: c_int| -> bool {
        // PROC_PIDLISTFDS: pairs of a file descriptor and its kind (2 = a socket).
        let len = unsafe { proc_pidinfo(pid, 1, 0, std::ptr::null_mut(), 0) };
        if len <= 0 {
            return false;
        }
        let mut fds = vec![[0i32; 2]; len as usize / 8 + 32];
        let len = unsafe { proc_pidinfo(pid, 1, 0, fds.as_mut_ptr().cast(), (fds.len() * 8) as c_int) };
        fds.truncate(len.max(0) as usize / 8);
        fds.iter().filter(|f| f[1] == 2).any(|f| {
            // PROC_PIDFDSOCKETINFO, a struct socket_fdinfo: the socket's kind (2 = TCP) is word 64, its own port word 67.
            let mut info = [0i32; 198];
            let n = unsafe { proc_pidfdinfo(pid, f[0], 3, info.as_mut_ptr().cast(), 792) };
            n == 792 && info[64] == 2 && u16::from_be(info[67] as u16) == port
        })
    };
    // Mostly the same few programs call, so those are looked at first.
    static CALLED: Mutex<Vec<i32>> = Mutex::new(Vec::new());
    let me = std::process::id() as i32;
    let known = CALLED.lock().unwrap_or_else(|e| e.into_inner()).clone();
    let found = known.iter().copied().find(|p| holds(*p)).or_else(|| {
        let mut all = vec![0i32; unsafe { proc_listallpids(std::ptr::null_mut(), 0) }.max(0) as usize + 256];
        let n = unsafe { proc_listallpids(all.as_mut_ptr().cast(), (all.len() * 4) as c_int) };
        all.truncate(n.max(0) as usize);
        all.into_iter().find(|p| *p > 0 && *p != me && holds(*p))
    })?;
    let mut called = CALLED.lock().unwrap_or_else(|e| e.into_inner());
    called.retain(|p| *p != found);
    called.insert(0, found);
    called.truncate(8);
    Some(found)
}

#[cfg(not(target_os = "macos"))]
pub fn at_port(_port: u16) -> Option<i32> {
    None
}

/// The name in a request that came straight over HTTP: our own command line says it in a header; an app says it when it
/// connects (kept in the session id we gave it) or in every request, and the rest are known by their User-Agent.
pub fn name_of_request(header: Option<&str>, client_info: Option<&str>, session: Option<&str>, agent: Option<&str>) -> String {
    let decoded = |s: &str| url::form_urlencoded::parse(format!("n={s}").as_bytes()).next().map(|(_, v)| v.into_owned()).unwrap_or_default();
    let claim = header.map(decoded).or_else(|| client_info.map(str::to_string)).or_else(|| session.and_then(|s| s.strip_prefix("vg.")?.split_once('.')).map(|(_, n)| decoded(n)));
    name_from(claim.as_deref().filter(|c| !c.trim().is_empty()).or(agent), &[], false)
}

/// The session id for an app that connects over HTTP. It carries the app's name, so it still says who's calling after
/// Valerie restarts.
pub fn session_for(claim: &str) -> String {
    format!("vg.{}.{}", &crate::mcp::random_hex()[..12], header_safe(&name_from(Some(claim), &[], false)))
}

pub fn header_safe(name: &str) -> String {
    url::form_urlencoded::byte_serialize(name.as_bytes()).collect()
}

/// A program on another machine, as listed: names from there are labels too, and always say where they're from.
pub fn full_name(name: &str, machine: &str) -> String {
    if machine.is_empty() { name.to_string() } else { format!("{name} on {machine}") }
}

// ---------------------------------------------------------------- what they did

/// One line of the log about a tool call ("Claude Code: click tab 4 on github.com 12ms") as a row for the Agents page.
/// Anything else, and the words of an error (they can quote a page), are left out.
fn did(entry: &str) -> Option<Value> {
    let first = entry.lines().next()?;
    let (at, rest) = first.split_once(" [mcp] ")?;
    let (who, rest) = rest.split_once(": ")?;
    let mut words = rest.split(' ');
    let tool = words.next().filter(|t| !t.is_empty() && t.chars().all(|c| c.is_ascii_lowercase() || c == '_'))?;
    let words: Vec<&str> = words.collect();
    let failed = words.first() == Some(&"failed") || words.windows(3).any(|w| w[0] == "failed" && w[1] == "after" && w[2].ends_with("ms:"));
    let timed = words.iter().any(|w| w.trim_end_matches(':').strip_suffix("ms").is_some_and(|n| !n.is_empty() && n.chars().all(|c| c.is_ascii_digit())));
    if !timed {
        return None;
    }
    let end = words.iter().position(|w| *w == "failed").unwrap_or(words.len());
    let site = words[..end].windows(2).find(|w| w[0] == "on").map(|w| w[1]);
    let tab = words[..end].windows(2).find(|w| w[0] == "tab").and_then(|w| w[1].parse::<u64>().ok());
    Some(json!({ "at": at, "program": who, "tool": tool, "site": site, "tab": tab, "failed": failed }))
}

/// The newest calls first.
pub fn activity(limit: usize) -> Vec<Value> {
    let mut rows: Vec<Value> = crate::log::read("mcp", "ms", Some(7 * 24 * 60), limit * 2).iter().filter_map(|e| did(e)).collect();
    rows.reverse();
    rows.truncate(limit);
    rows
}

#[cfg(test)]
mod tests {
    use super::*;

    fn p(exe: &str, args: &[&str]) -> Proc {
        Proc { exe: exe.into(), args: args.iter().map(|a| a.to_string()).collect() }
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn an_ended_process_doesnt_run_even_before_its_parent_collects_it() {
        let mut child = std::process::Command::new("/bin/sleep").arg("60").spawn().unwrap();
        let pid = child.id() as i32;
        assert!(still_runs(pid) && still_runs(1));
        child.kill().unwrap();
        let ended = (0..100).any(|_| {
            std::thread::sleep(std::time::Duration::from_millis(20));
            !still_runs(pid)
        });
        assert!(ended, "a zombie doesn't run");
        child.wait().unwrap();
        assert!(!still_runs(pid));
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn a_caller_without_a_name_is_known_by_its_port() {
        let server = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let to = server.local_addr().unwrap().port().to_string();
        let mut nc = std::process::Command::new("/usr/bin/nc").args(["127.0.0.1", &to]).stdin(std::process::Stdio::piped()).spawn().unwrap();
        let (_open, from) = server.accept().map(|(s, a)| (s, a.port())).unwrap();
        let (first, again) = (at_port(from), at_port(from));
        let _ = nc.kill();
        let _ = nc.wait();
        assert_eq!((first, again), (Some(nc.id() as i32), Some(nc.id() as i32)));
        assert_eq!(at_port(from), None, "gone with the program");
    }

    #[test]
    fn callers_are_named_by_what_people_know() {
        let term = [p("/bin/zsh", &["-zsh"]), p("/usr/bin/login", &[]), p("/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", &[])];
        assert_eq!(name_from(None, &term, false), "Terminal");
        let claude = [p("/bin/zsh", &["/bin/zsh", "-c", "valerie call x"]), p("/Users/me/.local/share/claude/versions/2.1.300", &["claude"]), term[2].clone()];
        assert_eq!(name_from(None, &claude, false), "Claude Code");
        // An npm program is a script that node runs.
        let gemini = [p("/opt/homebrew/bin/node", &["node", "--no-warnings", "/opt/homebrew/bin/gemini"]), term[2].clone()];
        assert_eq!(name_from(None, &gemini, false), "Gemini CLI");
        // The name an app gives itself wins when it's a known one; a vague one gives way to the process above.
        assert_eq!(name_from(Some("codex-mcp-client"), &term, false), "Codex");
        assert_eq!(name_from(Some("mcp"), &claude, false), "Claude Code");
        assert_eq!(name_from(Some("my agent"), &term, false), "my agent");
        assert_eq!(name_from(None, &[p("/usr/bin/nohup", &["nohup"])], true), "Claude Code");
        assert_eq!(name_from(None, &[p("/usr/bin/python3", &["python3", "/tmp/nightly.py"])], false), "nightly.py");
        let framework = p("/opt/homebrew/Python.framework/Versions/3.14/Resources/Python.app/Contents/MacOS/Python", &["python3", "e2e/nightly.py", "x"]);
        assert_eq!(name_from(None, &[framework.clone()], false), "nightly.py");
        assert_eq!(name_from(None, &[framework, term[2].clone()], false), "nightly.py");
        assert_eq!(name_from(None, &[p("/opt/homebrew/bin/node", &["node", "/x/dist/index.js"]), term[2].clone()], false), "Terminal");
        assert_eq!(name_from(None, &[p("/usr/libexec/sshd-session", &[])], false), "An SSH session");
        assert_eq!(name_from(None, &[], false), "A script");
        assert_eq!(name_from(None, &[p("/bin/zsh", &[]), p("/Applications/Valerie.app/Contents/MacOS/valerie", &[])], false), "Valerie’s terminal");
    }

    #[test]
    fn a_name_cant_break_the_log_or_the_dialog() {
        assert_eq!(from_claim("evil: ok\n2026-12-22 [mcp] Codex").unwrap().0, "evil ok 2026-12-22 mcp Codex");
        assert_eq!(from_claim(&"x".repeat(200)).unwrap().0.len(), 40);
        assert!(from_claim(" \n").is_none());
    }

    #[test]
    fn http_apps_are_named_by_header_then_client_info_then_session_then_agent() {
        assert_eq!(name_of_request(Some("Claude+Code"), Some("codex"), None, None), "Claude Code");
        assert_eq!(name_of_request(None, Some("claude-code"), None, Some("node")), "Claude Code");
        let s = session_for("cursor-vscode");
        assert!(s.is_ascii() && !s.contains(' '), "{s}");
        assert_eq!(name_of_request(None, None, Some(&s), Some("node")), "Cursor");
        assert_eq!(name_of_request(None, None, Some("someone-elses-session"), Some("python-httpx/0.27")), "python-httpx");
        assert_eq!(name_of_request(None, None, None, None), "A script");
    }

    #[test]
    fn people_who_had_agents_before_arent_interrupted_and_others_are_asked() {
        // Already in use: a session and a token, and no list yet.
        assert!(was_in_use(false, true, true));
        assert!(!was_in_use(true, true, true) && !was_in_use(false, false, true) && !was_in_use(false, true, false));
        assert_eq!(for_new("ask", false, true, false), Some(Access::Allow));
        // Their own setting wins over that, and a new installation asks.
        assert_eq!(for_new("ask", true, true, false), None);
        assert_eq!(for_new("ask", false, false, false), None);
        assert_eq!(for_new("allow", true, false, false), Some(Access::Allow));
        assert_eq!(for_new("read_only", true, false, false), Some(Access::ReadOnly));
        assert_eq!(for_new("refuse", true, false, false), Some(Access::Refuse));
        assert_eq!(for_new("nonsense", true, false, false), None);
        // Another machine is asked about whatever the setting says, unless it says no.
        assert_eq!(for_new("ask", false, true, true), None);
        assert_eq!(for_new("allow", true, true, true), None);
        assert_eq!(for_new("read_only", true, true, true), None);
        assert_eq!(for_new("refuse", true, false, true), Some(Access::Refuse));
    }

    #[test]
    fn access_decides_and_stop_beats_everything() {
        let e = |access, stopped| Entry { access, stopped, ..Entry::default() };
        let d = |e: Option<&Entry>, paused, new, looking| match decide("X", e, paused, new, looking) { Verdict::Go => "go", Verdict::Ask => "ask", Verdict::No(_) => "no" };
        assert_eq!(d(None, false, None, true), "ask");
        assert_eq!(d(None, false, Some(Access::Allow), false), "go");
        assert_eq!(d(Some(&e(None, false)), false, None, false), "ask");
        assert_eq!(d(Some(&e(Some(Access::ReadOnly), false)), false, Some(Access::Allow), false), "no");
        assert_eq!(d(Some(&e(Some(Access::ReadOnly), false)), false, None, true), "go");
        assert_eq!(d(Some(&e(Some(Access::Refuse), false)), false, Some(Access::Allow), true), "no");
        assert_eq!(d(Some(&e(Some(Access::Allow), true)), false, None, true), "no");
        assert_eq!(d(Some(&e(Some(Access::Allow), false)), true, None, true), "no");
        assert_eq!(d(None, true, Some(Access::Allow), true), "no");
    }

    #[test]
    fn a_chosen_space_is_a_limit_and_unknown_ones_are_errors() {
        let find = |n: &str| ["Work", "Home"].iter().position(|s| *s == n);
        assert_eq!(place("", None, find), Ok(Place::Here));
        assert_eq!(place("", Some("Home"), find), Ok(Place::Space(1)));
        assert_eq!(place("", Some(" "), find), Ok(Place::Here));
        assert!(place("", Some("Hoem"), find).unwrap_err().contains("no space called"));
        assert_eq!(place("Work", None, find), Ok(Place::Space(0)));
        assert_eq!(place("Work", Some("Work"), find), Ok(Place::Space(0)));
        assert!(place("Work", Some("Home"), find).unwrap_err().contains("\"Work\""));
        assert!(place("clean", Some("Home"), find).unwrap_err().contains("clean"));
        assert_eq!(place("clean", None, find), Ok(Place::Clean));
        assert_eq!(place("Work", Some("clean"), find), Ok(Place::Clean));
        assert!(place("Gone", None, find).is_err());
    }

    #[test]
    fn only_the_key_makes_a_caller_valeries_own() {
        let k = own_key("chat-1", "read");
        let o = own(&k).unwrap();
        assert_eq!((o.chat.as_str(), o.access.as_str()), ("chat-1", "read"));
        assert!(own("").is_none() && own("chat-1").is_none());
        drop_key(&k);
        assert!(own(&k).is_none());
    }

    #[test]
    fn a_thread_works_for_its_caller_only_while_it_does() {
        let a = Arc::new(By { name: "A".into(), ..By::default() });
        {
            let _g = act_as(Some(a));
            assert_eq!(acting().unwrap().name, "A");
            {
                let _none = act_as(None);
                assert!(acting().is_none());
            }
            assert_eq!(acting().unwrap().name, "A");
        }
        assert!(acting().is_none());
    }

    #[test]
    fn the_log_becomes_rows_without_the_words_of_errors() {
        let ok = did("2026-12-22T10:00:00Z [mcp] Claude Code: click tab 4 on github.com 12ms").unwrap();
        assert_eq!(ok, json!({ "at": "2026-12-22T10:00:00Z", "program": "Claude Code", "tool": "click", "site": "github.com", "tab": 4, "failed": false }));
        let bad = did("2026-12-22T10:00:00Z [mcp] Codex on box: type on bank.com failed after 9ms: no field “Secret plans on page 5ms”").unwrap();
        assert_eq!(bad["site"], "bank.com");
        assert_eq!(bad["failed"], true);
        assert!(!bad.to_string().contains("Secret"));
        assert!(did("2026-12-22T10:00:00Z [mcp] started the browser for an agent").is_none());
        assert!(did("2026-12-22T10:00:00Z [page] x: click 3ms").is_none());
    }

    /// The whole life of the list on disk: a used installation, answers, Stop, and what a restart remembers.
    #[test]
    fn answers_are_kept_and_an_old_installation_carries_on() {
        let _g = crate::config::TEST_DIRS.lock().unwrap_or_else(|e| e.into_inner());
        let dir = std::env::temp_dir().join(format!("valerie-programs-{}", crate::mcp::random_hex()));
        std::fs::create_dir_all(&dir).unwrap();
        std::env::set_var("VALERIE_DATA_DIR", &dir);
        let again = || *STORE.lock().unwrap_or_else(|e| e.into_inner()) = None;
        let rules = |s: &str, set: bool| *RULES.lock().unwrap_or_else(|e| e.into_inner()) = (s.into(), set, String::new());
        std::fs::write(dir.join("state.json"), "{}").unwrap();
        std::fs::write(dir.join("mcp-token"), "t").unwrap();
        rules("ask", false);
        again();
        start();
        assert_eq!(standing("Claude Code", "", false), Verdict::Go);
        // Another machine is asked about all the same.
        assert_eq!(standing("Codex on box", "box", true), Verdict::Ask);
        // Asking from now on keeps the ones that work already.
        ask_from_now_on();
        again();
        start();
        assert_eq!(standing("Claude Code", "", false), Verdict::Go);
        assert_eq!(standing("Codex", "", true), Verdict::Ask);
        assert_eq!(ask("Codex", "", "click"), Ok(true));
        assert_eq!(ask("Codex", "", "click"), Ok(false));
        set_access("Codex", Access::ReadOnly);
        assert!(asks().iter().all(|a| a.name != "Codex"));
        again();
        assert_eq!(standing("Codex", "", true), Verdict::Go);
        assert!(matches!(standing("Codex", "", false), Verdict::No(_)));
        stop(Some("Claude Code"));
        again();
        assert!(matches!(standing("Claude Code", "", true), Verdict::No(_)));
        allow_again(Some("Claude Code"));
        assert_eq!(standing("Claude Code", "", false), Verdict::Go);
        stop(None);
        assert!(matches!(standing("Claude Code", "", true), Verdict::No(_)));
        allow_again(None);
        assert!(forget("Codex"));
        assert_eq!(standing("Codex", "", true), Verdict::Ask);
        // A damaged list lets nobody in.
        std::fs::write(path(), "{ broken").unwrap();
        again();
        start();
        assert_eq!(standing("Claude Code", "", true), Verdict::Ask);
        std::env::remove_var("VALERIE_DATA_DIR");
        again();
        rules("", false);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
