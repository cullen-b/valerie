//! "Ask from your phone": the phone writes what you'd like changed about Valerie into its own (encrypted) sync file, one
//! of your computers claims it, and that computer's AI answers with settings to change. The AI has as little power as its
//! CLI allows (`Mode::PageOnly`): it only names settings, and only those in `allowed` are ever written.
//!
//! Who does it: a computer writes a claim into its own file and syncs. Git takes one push at a time, so the second
//! computer to push has the first one's claim in front of it by then and steps back. One request at a time, on all of them
//! together, because a list (buttons, scripts) is always written whole.
use crate::config::{self, Config};
use crate::sync::DeviceTabs;
use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use serde_yaml::Value;
use std::path::PathBuf;

/// The commands the phone's buttons and gestures know (ValerieCore/Shortcuts.swift has the same list).
pub const PHONE_COMMANDS: &[&str] = &[
    "open_command_bar", "new_tab", "close_tab", "reopen_closed_tab", "new_private_window", "copy_url", "toggle_sidebar", "toggle_pin", "reload", "back",
    "forward", "find_in_page", "sync", "open_config", "downloads", "next_tab", "prev_tab", "next_space", "prev_space", "unsplit", "home", "save_page", "share",
    "desktop_site", "scan", "speak", "clear_today", "scroll_top", "scroll_bottom", "customize", "filter_page", "compare_tabs",
    "page_tools", "reader_view", "read_later", "reading_list", "translate_page", "toggle_dark_page", "print", "save_pdf", "zoom_in",
    "zoom_out", "zoom_reset", "toggle_ad_blocking", "history", "ask_page", "send_tab", "passwords", "extensions", "submit_issue",
    "hide_element", "mini_player", "copy_markdown", "tab_grid",
];

/// What `mobile.page_tools` can list, as the phone's `PageTool` has it.
pub const PAGE_TOOLS: &[&str] =
    &["reader", "read_later", "translate", "ask_page", "hide_element", "mini_player", "copy_markdown", "send_tab", "extensions", "text_size", "dark_page",
      "ad_blocking", "desktop_site", "print", "save_pdf", "forget_site"];

const WEEK: u64 = 7 * 24 * 3600;
/// After a request, look for the next one this often and for this long: people try things step by step.
pub const HOT_SECONDS: u64 = 10;
const HOT_FOR: u64 = 10 * 60;
/// How long the AI gets for one try.
const TRY: std::time::Duration = std::time::Duration::from_secs(300);
/// An answer later than this after the claim isn't used (the computer slept, say).
const CLAIM_LASTS: u64 = 15 * 60;
/// From then on another computer may take the request. Longer, so that the first one's change is up by then.
const CLAIM_BLOCKS: u64 = 25 * 60;

/// One request, as the phone writes it.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Ask {
    pub id: String,
    pub at: u64,
    pub text: String,
    /// What was held for "Change This…", in words.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub about: String,
    /// The device and what's on its screen, in words.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub context: String,
    /// Take back the change made for this request instead.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub undo: String,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub cancelled: bool,
}

/// What a computer says about it, in its own file.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Answer {
    pub id: String,
    pub at: u64,
    /// claimed | done | failed | cancelled
    pub state: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub text: String,
    /// There's something to take back.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub undo: bool,
}

/// What one request changed, kept on this computer so that it can be taken back.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
struct Kept {
    ask: Ask,
    before: String,
    after: String,
    /// Each setting that changed, with its value until then and since.
    old: Vec<(Vec<String>, Value, Value)>,
    changes: Vec<Change>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Change {
    pub set: Vec<String>,
    #[serde(default)]
    pub to: Value,
}

/// The color or icon of a space that somebody picked on their phone, or the Mobile space's name, as the phone's file has it.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct PhoneColor {
    pub set: Vec<String>,
    pub to: Value,
    /// What the setting said until then, as far as the phone knew: a computer where it says something else by now keeps that.
    pub from: Vec<Value>,
    pub at: u64,
}

#[derive(Debug, PartialEq)]
pub struct Reply {
    pub summary: String,
    pub changes: Vec<Change>,
}

#[derive(Debug, PartialEq)]
pub enum Job {
    /// Have the AI answer this one.
    Run(Ask),
    /// Take back what the request with this id changed.
    Undo { ask: Ask, of: String },
    Stop(String),
}

/// This computer's side of it.
#[derive(Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Desk {
    answers: Vec<Answer>,
    kept: Vec<Kept>,
    /// The newest color taken from each phone for each space, so that an old one doesn't come back.
    colors: std::collections::HashMap<String, u64>,
    /// The newest of each phone's changes to the spaces that this computer has taken.
    pub took_spaces: std::collections::BTreeMap<String, u64>,
    /// Ids this computer is working on now.
    #[serde(skip)]
    running: Vec<String>,
    /// The settings as each request's AI was shown them.
    #[serde(skip)]
    seen: std::collections::HashMap<String, Value>,
    #[serde(skip)]
    hot_until: u64,
}

fn path() -> PathBuf {
    config::data_dir().join("phone-requests.json")
}

impl Desk {
    /// What's left from the last run. A request that was being worked on then won't get its answer any more.
    pub fn load() -> Desk {
        let mut d: Desk = std::fs::read_to_string(path()).ok().and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default();
        for a in d.answers.iter_mut().filter(|a| a.state == "claimed") {
            (a.state, a.text) = ("failed".into(), "Valerie closed on your computer before this was done. Ask again.".into());
        }
        d
    }

    pub fn save(&mut self) {
        let n = self.answers.len().saturating_sub(200);
        self.answers.drain(..n);
        let n = self.kept.len().saturating_sub(20);
        self.kept.drain(..n);
        if let Ok(s) = serde_json::to_string(self) {
            let _ = std::fs::write(path(), s);
        }
    }

    /// The answers that go into this computer's file.
    pub fn published(&self, now: u64) -> Vec<Answer> {
        let new: Vec<&Answer> = self.answers.iter().filter(|a| now.saturating_sub(a.at) < WEEK).collect();
        new[new.len().saturating_sub(20)..].iter().map(|a| (*a).clone()).collect()
    }

    /// Whether to look again soon instead of after `sync.interval_minutes`.
    pub fn hot(&self, now: u64) -> bool {
        now < self.hot_until
    }

    /// After a sync that worked: `sent` is what this computer's file said in it, so any claim in there now stands in the
    /// repo. Returns what to do now, and whether this computer's file changed and has to go up.
    pub fn look(&mut self, devices: &[DeviceTabs], sent: &[Answer], able: bool, now: u64) -> (Vec<Job>, bool) {
        let (mut jobs, mut news) = (Vec::new(), false);
        let mut asks: Vec<&Ask> = devices.iter().flat_map(|d| &d.asks).filter(|a| !a.id.is_empty() && now.saturating_sub(a.at) < WEEK).collect();
        asks.sort_by_key(|a| a.at);
        let stands = |a: &Answer| a.state != "claimed" || now.saturating_sub(a.at) < CLAIM_BLOCKS;
        let mut busy = devices.iter().flat_map(|d| &d.answers).chain(&self.answers).any(|a| a.state == "claimed" && stands(a));
        for ask in asks {
            let theirs = devices.iter().any(|d| d.answers.iter().any(|a| a.id == ask.id && stands(a)));
            let mine = self.answers.iter().position(|a| a.id == ask.id);
            if mine.is_some_and(|i| self.answers[i].state == "claimed") {
                self.hot_until = now + HOT_FOR;
            }
            match mine {
                Some(i) if self.answers[i].state == "claimed" => {
                    let running = self.running.contains(&ask.id);
                    if ask.cancelled {
                        if running {
                            jobs.push(Job::Stop(ask.id.clone()));
                        }
                        self.finish(&ask.id, "cancelled", "", false, now);
                        news = true;
                    } else if !running && sent.iter().any(|a| a.id == ask.id) {
                        if theirs {
                            // Another computer's claim got there first.
                            self.answers.remove(i);
                            news = true;
                        } else {
                            self.running.push(ask.id.clone());
                            jobs.push(Job::Run(ask.clone()));
                        }
                    }
                }
                Some(_) => {}
                None if theirs || ask.cancelled => {}
                // Only the computer that made a change can take it back.
                None if !ask.undo.is_empty() => {
                    if self.kept.iter().any(|k| k.ask.id == ask.undo) {
                        jobs.push(Job::Undo { ask: ask.clone(), of: ask.undo.clone() });
                    } else if self.answers.iter().any(|a| a.id == ask.undo && a.state == "done") {
                        self.finish(&ask.id, "failed", "That can't be changed back any more.", false, now);
                        news = true;
                    }
                }
                None if able && !busy => {
                    busy = true;
                    self.hot_until = now + HOT_FOR;
                    self.answers.push(Answer { id: ask.id.clone(), at: now, state: "claimed".into(), ..Default::default() });
                    news = true;
                }
                None => {}
            }
        }
        if news {
            self.save();
        }
        (jobs, news)
    }

    /// The colors in phones' files that this computer hasn't dealt with yet and that still fit its settings, oldest first.
    pub fn colors_to_take(&mut self, devices: &[DeviceTabs], c: &Config) -> Vec<Change> {
        let mut all: Vec<(&str, &PhoneColor)> = devices.iter().flat_map(|d| d.colors.iter().map(|x| (d.id.as_str(), x))).collect();
        all.retain(|(id, x)| is_look(&x.set, c) && self.colors.get(&format!("{id} {}", x.set.join("."))).is_none_or(|t| x.at > *t));
        if all.is_empty() {
            return Vec::new();
        }
        let Ok(now) = settings() else { return Vec::new() };
        all.sort_by_key(|(_, x)| x.at);
        let mut out: Vec<Change> = Vec::new();
        for (id, x) in all {
            self.colors.insert(format!("{id} {}", x.set.join(".")), x.at);
            let is = plain(out.iter().rev().find(|o| o.set == x.set).map(|o| &o.to).or(at(&now, &x.set)));
            if is != plain(Some(&x.to)) && x.from.iter().any(|f| plain(Some(f)) == is) && look_ok(&x.set, &x.to, c) {
                out.push(Change { set: x.set.clone(), to: x.to.clone() });
            }
        }
        self.save();
        out
    }

    pub fn working_on(&self, id: &str) -> bool {
        self.running.iter().any(|r| r == id)
    }

    /// Whether it's too late to change anything for this request: another computer may have done it by now.
    pub fn too_late(&self, id: &str, now: u64) -> bool {
        self.answers.iter().any(|a| a.id == id && a.state == "claimed" && now.saturating_sub(a.at) >= CLAIM_LASTS)
    }

    pub fn finish(&mut self, id: &str, state: &str, text: &str, undo: bool, now: u64) {
        self.running.retain(|r| r != id);
        self.seen.remove(id);
        self.answers.retain(|a| a.id != id);
        self.answers.push(Answer { id: id.into(), at: now, state: state.into(), text: text.chars().take(600).collect(), undo });
        self.hot_until = now + HOT_FOR;
        self.save();
    }

    /// Make the changes a reply names, all of them or none.
    pub fn apply(&mut self, ask: &Ask, reply: &Reply, now: u64) -> Result<()> {
        if !reply.changes.is_empty() {
            if let Some(seen) = self.seen.get(&ask.id) {
                let now = settings()?;
                if let Some(c) = reply.changes.iter().find(|c| at(seen, &c.set) != at(&now, &c.set)) {
                    bail!("`{}` was changed on the computer in the meantime", c.set.join("."));
                }
            }
            let (before, after, old) = write_changes(&reply.changes)?;
            self.kept.push(Kept { ask: ask.clone(), before, after, old, changes: reply.changes.clone() });
        }
        self.finish(&ask.id, "done", &reply.summary, !reply.changes.is_empty(), now);
        Ok(())
    }

    pub fn undo(&mut self, ask: &Ask, of: &str, now: u64) {
        let Some(i) = self.kept.iter().position(|k| k.ask.id == of) else { return };
        let k = self.kept[i].clone();
        let file = config::config_path();
        let result = if std::fs::read_to_string(&file).unwrap_or_default() == k.after {
            std::fs::write(&file, &k.before).map_err(Into::into)
        } else {
            // Other things changed since: only these settings go back, unless they were changed again themselves.
            settings().and_then(|now| {
                if k.old.iter().any(|(p, _, new)| at(&now, p).unwrap_or(&Value::Null) != new) {
                    bail!("it was changed again since then. Ask for what you want instead");
                }
                let back: Vec<Change> = k.old.iter().rev().map(|(p, v, _)| Change { set: p.clone(), to: v.clone() }).collect();
                write_changes(&back).map(|_| ())
            })
        };
        match result {
            Ok(()) => {
                self.kept.remove(i);
                if let Some(a) = self.answers.iter_mut().find(|a| a.id == of) {
                    a.undo = false;
                }
                self.finish(&ask.id, "done", "Changed back.", false, now);
            }
            Err(e) => self.finish(&ask.id, "failed", &format!("Couldn't change it back: {e:#}"), false, now),
        }
    }

    /// What this phone asked in the last hour, so "a bit smaller" makes sense.
    fn before(&self, now: u64) -> String {
        let old: Vec<String> = self
            .kept
            .iter()
            .filter(|k| now.saturating_sub(k.ask.at) < 3600)
            .map(|k| format!("- {:?} -> {}", k.ask.text, serde_json::to_string(&k.changes).unwrap_or_default()))
            .collect();
        old[old.len().saturating_sub(5)..].join("\n")
    }

    pub fn prompt(&mut self, c: &Config, ask: &Ask, now: u64) -> String {
        if let Ok(s) = settings() {
            self.seen.insert(ask.id.clone(), s);
        }
        let user: Value = std::fs::read_to_string(config::config_path()).ok().and_then(|t| serde_yaml::from_str(&t).ok()).unwrap_or_default();
        prompt(c, &user, ask, &self.before(now))
    }
}

/// The only settings a request may change: how the phone looks and works, and the look of spaces. Nothing here runs
/// anything on a computer.
fn allowed(path: &[String]) -> bool {
    let p: Vec<&str> = path.iter().map(String::as_str).collect();
    match p.as_slice() {
        // Where its traffic goes is for the person at the computer.
        ["mobile", "vpn", ..] => false,
        // Neither may an AI, or what it read, take Face ID away from the passwords.
        ["mobile", "passwords", ..] => false,
        ["mobile", _, ..] | ["themes", _, ..] => true,
        ["liquid_glass"] | ["search_engine"] | ["routes"] | ["tabs", "archive_after_hours"] => true,
        ["spaces", _, "theme" | "icon"] | ["spaces", _, "settings", "liquid_glass" | "search_engine"] => true,
        _ => false,
    }
}

/// What a phone can pick for a space, where the settings let it.
fn is_look(set: &[String], c: &Config) -> bool {
    match set.iter().map(String::as_str).collect::<Vec<_>>().as_slice() {
        ["mobile", "space", "theme"] | ["spaces", _, "theme"] => c.mobile.space_colors,
        ["mobile", "space", "icon" | "name"] | ["spaces", _, "icon"] => c.mobile.space_editing,
        _ => false,
    }
}

fn look_ok(set: &[String], to: &Value, c: &Config) -> bool {
    let text = |most: usize| to.as_str().is_some_and(|s| s.chars().count() <= most && !s.chars().any(char::is_control));
    match set.last().map(String::as_str) {
        // One emoji can be a dozen characters.
        Some("icon") => text(16),
        Some("name") => text(60) && to.as_str().is_some_and(|n| !n.trim().is_empty() && !c.spaces.iter().any(|s| s.name.eq_ignore_ascii_case(n))),
        _ => color_ok(to, c),
    }
}

/// A theme's name, or colors of your own as `#rrggbb`: they end up in style sheets, so nothing else passes.
pub fn color_ok(to: &Value, c: &Config) -> bool {
    let hex = |v: &str| v.len() == 7 && v.starts_with('#') && v[1..].bytes().all(|b| b.is_ascii_hexdigit());
    match serde_yaml::from_value(to.clone()) {
        Ok(config::ThemeRef::Named(n)) => c.theme_names().contains(&n),
        Ok(config::ThemeRef::Inline(t)) => {
            ["dark", "light"].contains(&t.mode.as_str()) && (1..=2).contains(&t.background.len()) && t.background.iter().chain([&t.accent]).chain(&t.foreground).all(|v| hex(v))
        }
        Err(_) => false,
    }
}

/// A theme to compare: a part that's empty is the same as one that isn't there.
fn plain(v: Option<&Value>) -> Value {
    let mut v = v.cloned().unwrap_or_default();
    if let Some(m) = v.as_mapping_mut() {
        m.retain(|_, x| !x.is_null());
    }
    v
}

fn prompt(c: &Config, user: &Value, ask: &Ask, before: &str) -> String {
    let mut reference = String::new();
    for p in [&["liquid_glass"][..], &["search_engine"], &["tabs", "archive_after_hours"], &["routes"], &["themes"], &["spaces"], &["mobile"]] {
        if p.len() > 1 {
            reference.push_str(&format!("{}:\n", p[0]));
        }
        reference.push_str(&config::reference(p).unwrap_or_default());
        reference.push_str("\n\n");
    }
    let mut mine = serde_yaml::Mapping::new();
    for k in ["liquid_glass", "search_engine", "routes", "themes", "spaces", "mobile"] {
        if let Some(v) = user.get(k) {
            mine.insert(k.into(), v.clone());
        }
    }
    let mine = if mine.is_empty() { "(none: all defaults)".to_string() } else { serde_yaml::to_string(&mine).unwrap_or_default() };
    let line = |label: &str, s: &str| if s.trim().is_empty() { String::new() } else { format!("{label}: {}\n", s.trim()) };
    format!(
        "You customise Valerie, a web browser, on someone's iPhone or iPad. They sent the request at the end from that phone. You have no \
         tools and can't ask back: answer with ONE JSON object and nothing else.\n\n\
         {{\"summary\": \"…\", \"changes\": [{{\"set\": [\"mobile\", \"bar\", \"reload_button\"], \"to\": false}}]}}\n\n\
         - `set` is the path of a setting, `to` its new value; null puts the default back. A list (buttons, widgets, scripts, routes, sites) is \
         always given whole: repeat the items they already have. One space is set by its name: [\"spaces\", \"Work\", \"theme\"] or \"icon\".\n\
         - You can only change what the reference below lists. Prefer settings under `mobile`: the others change their computers too.\n\
         - Make the smallest change that does what they ask. If a setting does it, use that; otherwise build it from `buttons`, `gestures`, \
         `widgets` or `scripts`. Scripts run in web pages only: build elements with createElement and textContent, never innerHTML, and \
         cope with pages that change after they load. Use css alone when it's enough.\n\
         - `summary` is one short, plain sentence to them about what changed (at most 90 characters), without setting names. If it can't \
         be done, leave `changes` empty and say so there in a sentence or two, with the closest thing you could do instead.\n{extra}\n\
         # Settings they can have, with the defaults\n```yaml\n{reference}```\n\n# What they have set themselves\n```yaml\n{mine}```\n\n{before}\
         # The request\n{about}{context}Request: {text}",
        extra = c.extra_instructions("customize"),
        before = if before.is_empty() { String::new() } else { format!("# What they asked in the last hour, and what you changed\n{before}\n\n") },
        about = line("They held this and chose \"Change This…\"", &ask.about),
        context = line("Their screen", &ask.context),
        text = ask.text.trim().chars().take(2000).collect::<String>(),
    )
}

/// The JSON object in what the AI said, whatever is around it.
pub fn read_reply(text: &str) -> Result<Reply> {
    #[derive(Deserialize)]
    struct Raw {
        #[serde(default)]
        summary: String,
        #[serde(default)]
        changes: Vec<Change>,
    }
    let mut problem = None;
    for (i, _) in text.match_indices('{') {
        match serde_json::Deserializer::from_str(&text[i..]).into_iter::<Raw>().next() {
            Some(Ok(r)) if !r.summary.trim().is_empty() => return Ok(Reply { summary: r.summary.trim().to_string(), changes: r.changes }),
            Some(Err(e)) if problem.is_none() => problem = Some(e.to_string()),
            _ => {}
        }
    }
    bail!("the answer wasn't the JSON object that was asked for{}", problem.map(|p| format!(" ({p})")).unwrap_or_default())
}

/// The settings all your computers share, with the defaults filled in.
fn settings() -> Result<Value> {
    Config::merged_shared(&std::fs::read_to_string(config::config_path()).unwrap_or_default())
}

fn at<'a>(v: &'a Value, path: &[String]) -> Option<&'a Value> {
    path.iter().try_fold(v, |v, k| match v {
        // A space goes by its name.
        Value::Sequence(l) => l.iter().find(|s| s.get("name").and_then(Value::as_str) == Some(k)),
        _ => v.get(k.as_str()),
    })
}

/// `value` under `path` in the settings file's text, laid out over lines so people can read it, with the rest untouched.
fn put(text: &str, path: &[&str], value: &Value) -> Result<String> {
    let mut want: Value = serde_yaml::from_str(text).context("config.yaml can't be read")?;
    if want.is_null() {
        want = Value::Mapping(Default::default());
    }
    let mut spot = &mut want;
    for k in path {
        if !spot.is_mapping() {
            *spot = Value::Mapping(Default::default());
        }
        spot = spot.as_mapping_mut().context("not a map")?.entry((*k).into()).or_insert(Value::Null);
    }
    *spot = value.clone();
    let empty = value.as_sequence().is_some_and(|l| l.is_empty()) || value.as_mapping().is_some_and(|m| m.is_empty());
    let one_line = serde_json::to_string(value)?;
    let lines = serde_yaml::to_string(value)?;
    // As people write it, or deep enough for any file: a block only has to stand further in than its key.
    let block = |step: usize| format!("\n{}", lines.trim_end().lines().map(|l| if l.is_empty() { String::new() } else { format!("{}{l}", " ".repeat(path.len() * step)) }).collect::<Vec<_>>().join("\n"));
    let scalar = !(value.is_sequence() || value.is_mapping());
    let tries = if scalar || empty { vec![one_line] } else { vec![block(2), block(4), one_line] };
    for v in &tries {
        if let Some(t) = config::set_in_text(text, path, v).map(|t| if v.starts_with('\n') { t.replacen(&format!(": {v}"), &format!(":{v}"), 1) } else { t }) {
            if serde_yaml::from_str::<Value>(&t).is_ok_and(|got| got == want) {
                return Ok(t);
            }
        }
    }
    // A parent written on one line, like `mobile: { tour: false }`: only that one is laid out anew.
    let Some((_, parents)) = path.split_last().filter(|(_, p)| !p.is_empty()) else { bail!("`{}` can't be changed in the way config.yaml is written", path.join(".")) };
    let whole = parents.iter().try_fold(&want, |v, k| v.get(*k)).cloned().unwrap_or_default();
    put(text, parents, &whole)
}

/// Like `put`, for one item of `spaces`: only that space's lines change. None when the file has them on one line.
fn put_space(text: &str, name: &str, path: &[&str], value: &Value) -> Option<String> {
    let lines: Vec<&str> = text.lines().collect();
    let indent = |l: &str| l.len() - l.trim_start().len();
    let blank = |l: &str| l.trim().is_empty() || l.trim_start().starts_with('#');
    let first = lines.iter().position(|l| l.starts_with("spaces:"))? + 1;
    let dash = indent(lines[first..].iter().find(|l| !blank(l))?);
    let end = (first..lines.len()).find(|&i| !blank(lines[i]) && (indent(lines[i]) < dash || indent(lines[i]) == dash && !lines[i].trim_start().starts_with("- "))).unwrap_or(lines.len());
    let starts: Vec<usize> = (first..end).filter(|&i| indent(lines[i]) == dash && lines[i].trim_start().starts_with("- ")).collect();
    for (n, &from) in starts.iter().enumerate() {
        let to = starts.get(n + 1).copied().unwrap_or(end);
        let to = (from + 1..to).rev().find(|&i| !blank(lines[i])).map_or(from + 1, |i| i + 1);
        let deep = dash + 1 + indent(&lines[from][dash + 1..]);
        // The item as a file of its own.
        let own: Option<Vec<&str>> = lines[from..to].iter().enumerate().map(|(i, l)| if i == 0 || indent(l) >= deep { l.get(deep..) } else { blank(l).then(|| l.trim_start()) }).collect();
        let own = own?.join("\n") + "\n";
        let item: Value = serde_yaml::from_str(&own).ok()?;
        if item.get("name").and_then(Value::as_str) != Some(name) {
            continue;
        }
        if own.trim_start().starts_with('{') {
            return None;
        }
        let new = put(&own, path, value).ok()?;
        let pad = " ".repeat(deep);
        let new: Vec<String> = new.lines().enumerate().map(|(i, l)| if i == 0 { format!("{}{l}", &lines[from][..deep]) } else if l.is_empty() { String::new() } else { format!("{pad}{l}") }).collect();
        let out: Vec<String> = lines[..from].iter().map(|l| l.to_string()).chain(new).chain(lines[to..].iter().map(|l| l.to_string())).collect();
        return Some(out.join("\n") + "\n");
    }
    None
}

/// Write the changes to config.yaml, or none of them when one isn't allowed or Valerie couldn't load the result.
/// Returns the file before and after, and each setting's value until now and from now on.
#[allow(clippy::type_complexity)]
pub fn write_changes(changes: &[Change]) -> Result<(String, String, Vec<(Vec<String>, Value, Value)>)> {
    let file = config::config_path();
    let before = std::fs::read_to_string(&file).unwrap_or_default();
    let whole = Config::merged_shared(&before)?;
    let default: Value = serde_yaml::from_str(config::DEFAULT_YAML)?;
    let (mut text, mut old) = (before.clone(), Vec::new());
    for c in changes {
        let name = c.set.join(".");
        if !allowed(&c.set) {
            bail!("`{name}` can only be changed on the computer");
        }
        old.push((c.set.clone(), at(&whole, &c.set).cloned().unwrap_or_default()));
        let usual = at(&default, &c.set).cloned();
        let gone = c.to.is_null() && usual.is_none();
        let to = if c.to.is_null() { usual.unwrap_or_default() } else { c.to.clone() };
        if c.set[0] == "spaces" {
            let user: Value = serde_yaml::from_str(&text)?;
            let mut spaces = user.get("spaces").or(whole.get("spaces")).cloned().unwrap_or_default();
            let space = spaces.as_sequence_mut().and_then(|l| l.iter_mut().find(|s| s.get("name").and_then(Value::as_str) == Some(&c.set[1])));
            let mut spot = space.with_context(|| format!("there's no space called {:?}", c.set[1]))?;
            let (key, parents) = c.set[2..].split_last().context("no key")?;
            for k in parents {
                spot = spot.as_mapping_mut().with_context(|| format!("`{name}` can't be set"))?.entry(k.as_str().into()).or_insert(Value::Mapping(Default::default()));
            }
            let map = spot.as_mapping_mut().with_context(|| format!("`{name}` can't be set"))?;
            let to_is_null = to.is_null();
            if to_is_null {
                map.remove(key.as_str());
            } else {
                map.insert(key.as_str().into(), to);
            }
            // Only this space's lines when they allow it, so that notes next to the others stay.
            let path: Vec<&str> = c.set[2..].iter().map(String::as_str).collect();
            let own = if to_is_null { None } else { put_space(&text, &c.set[1], &path, &c.to) };
            text = match own.filter(|t| serde_yaml::from_str::<Value>(t).is_ok_and(|v| v.get("spaces") == Some(&spaces))) {
                Some(t) => t,
                None => put(&text, &["spaces"], &spaces)?,
            };
        } else if gone {
            // A setting without a default (a theme of their own) goes away.
            let (key, parents) = c.set.split_last().context("no key")?;
            let user: Value = serde_yaml::from_str(&text)?;
            if let Some(mut all) = at(&user, parents).cloned() {
                if all.as_mapping_mut().and_then(|m| m.remove(key.as_str())).is_some() {
                    text = put(&text, &parents.iter().map(String::as_str).collect::<Vec<_>>(), &all)?;
                }
            }
        } else {
            text = put(&text, &c.set.iter().map(String::as_str).collect::<Vec<_>>(), &to)?;
        }
    }
    let known = crate::config_problems().0;
    std::fs::write(&file, &text)?;
    let new: Vec<String> = crate::config_problems().0.into_iter().filter(|p| !known.contains(p)).collect();
    if !new.is_empty() {
        std::fs::write(&file, &before)?;
        bail!("{}", new.join("; "));
    }
    let after = Config::merged_shared(&text)?;
    let old = old.into_iter().map(|(p, was)| (p.clone(), was, at(&after, &p).cloned().unwrap_or_default())).collect();
    Ok((before, text, old))
}

/// Ask the AI (blocking).
pub fn ask_ai(id: &str, def: &config::AgentDef, prompt: &str) -> Result<String> {
    use crate::ai::Ev;
    let work = config::data_dir().join("agents").join("phone");
    std::fs::create_dir_all(&work)?;
    let (cmd, format) = crate::ai::build(def, crate::ai::Mode::PageOnly, prompt, None, true, &work, &crate::ai::Opts::default())?;
    let got = std::cell::RefCell::new((String::new(), String::new(), None::<String>));
    // `stream` only looks at the time when the AI says something, so one that hangs is stopped from here.
    let (done, wait) = std::sync::mpsc::channel::<()>();
    let name = run_name(id);
    std::thread::spawn(move || {
        if wait.recv_timeout(TRY + std::time::Duration::from_secs(5)) == Err(std::sync::mpsc::RecvTimeoutError::Timeout) {
            crate::ai::stop(&name);
        }
    });
    let ran = crate::ai::stream(&run_name(id), cmd, format, TRY, &|ev| {
        let mut g = got.borrow_mut();
        match ev {
            Ev::Delta { text } => g.0.push_str(&text),
            Ev::Block { text } => {
                g.0.push('\n');
                g.0.push_str(&text);
            }
            Ev::Final { text } => g.1 = text,
            Ev::Error { text } => g.2 = Some(text),
            _ => {}
        }
    });
    drop(done);
    ran?;
    let (streamed, whole, error) = got.into_inner();
    let text = if streamed.trim().is_empty() { whole } else { streamed };
    match error {
        Some(e) if text.trim().is_empty() => bail!("{e}"),
        _ => Ok(text),
    }
}

pub fn run_name(id: &str) -> String {
    format!("phone:{id}")
}

/// Mistakes in the phone's buttons, gestures, widgets and scripts, for `valerie check-config`.
pub fn problems(m: &config::MobileConfig) -> Vec<String> {
    let mut out = Vec::new();
    let mut step = |name: &str, s: &Value| {
        let keys: Vec<&str> = s.as_mapping().map(|m| m.keys().filter_map(Value::as_str).collect()).unwrap_or_default();
        let ok = match s {
            Value::String(c) => PHONE_COMMANDS.contains(&c.as_str()),
            _ => match keys.as_slice() {
                ["open"] | ["space"] | ["copy"] | ["script"] => s[keys[0]].as_str().is_some_and(|v| !v.trim().is_empty()),
                ["open", "in"] | ["in", "open"] => s["open"].is_string() && s["in"].as_str().is_some_and(|v| ["new_tab", "this_tab", "background"].contains(&v)),
                _ => false,
            },
        };
        if !ok {
            let s = serde_json::to_string(s).unwrap_or_default();
            out.push(format!("mobile: buttons: {name:?} does {s}; use one of {}, or open, space, copy or script", PHONE_COMMANDS.join(", ")));
        }
    };
    for b in &m.buttons {
        match &b.run {
            Value::Sequence(l) if !l.is_empty() => l.iter().for_each(|s| step(&b.name, s)),
            s => step(&b.name, s),
        }
    }
    let mut names = std::collections::HashSet::new();
    for b in &m.buttons {
        if b.name.trim().is_empty() || !names.insert(&b.name) {
            out.push(format!("mobile: buttons: every button needs a name of its own ({:?})", b.name));
        }
        for i in b.places.iter().filter(|i| !["bar", "menu", "start"].contains(&i.as_str())) {
            out.push(format!("mobile: buttons: {:?} is in {i:?}; use bar, menu or start", b.name));
        }
    }
    if !(50.0..=300.0).contains(&m.text_size) {
        out.push(format!("mobile: text_size is {}; use percent from 50 to 300", m.text_size));
    }
    for t in m.page_tools.iter().filter(|t| !PAGE_TOOLS.contains(&t.as_str())) {
        out.push(format!("mobile: page_tools has {t:?}; use {}", PAGE_TOOLS.join(", ")));
    }
    if !["any", "wifi", "never"].contains(&m.ad_list_downloads.as_str()) {
        out.push(format!("mobile: ad_list_downloads is {:?}; use any, wifi or never", m.ad_list_downloads));
    }
    let g = &m.gestures;
    for (key, does) in [("shake", &g.shake), ("three_finger_tap", &g.three_finger_tap), ("three_finger_swipe_up", &g.three_finger_swipe_up), ("three_finger_swipe_down", &g.three_finger_swipe_down)] {
        if does != "off" && !PHONE_COMMANDS.contains(&does.as_str()) && !names.contains(does) {
            out.push(format!("mobile: gestures.{key} is {does:?}; use off, the name of one of mobile.buttons, or one of {}", PHONE_COMMANDS.join(", ")));
        }
    }
    for w in &m.widgets {
        if [w.text.is_some(), w.links.is_some(), w.html.is_some()].iter().filter(|x| **x).count() != 1 {
            out.push(format!("mobile: widgets: {:?} needs one of text, links or html", w.name));
        }
        if !(40.0..=600.0).contains(&w.height) {
            out.push(format!("mobile: widgets: {:?} has height {}; use points from 40 to 600", w.name, w.height));
        }
    }
    let mut names = std::collections::HashSet::new();
    for s in &m.scripts {
        if s.name.trim().is_empty() || !names.insert(&s.name) {
            out.push(format!("mobile: scripts: every script needs a name of its own ({:?})", s.name));
        }
        if s.css.is_empty() && s.js.is_empty() {
            out.push(format!("mobile: scripts: {:?} needs css or js", s.name));
        }
        if s.sites.is_empty() || s.sites.iter().any(|x| x != "*" && (x.is_empty() || x.contains(['/', ':', '*', ' ']))) {
            out.push(format!("mobile: scripts: {:?} needs sites, each like reddit.com, or \"*\" for all of them", s.name));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(id: &str, at: u64) -> Ask {
        Ask { id: id.into(), at, text: "make the bar smaller".into(), ..Default::default() }
    }

    fn device(id: &str, asks: Vec<Ask>, answers: Vec<Answer>) -> DeviceTabs {
        DeviceTabs { device: id.into(), id: id.into(), updated: 1, spaces: vec![], favorites: vec![], favorites_modified: 0, asks, answers, shortcuts: vec![], ..Default::default() }
    }

    /// Runs `f` with its own config and data folders.
    fn with_config<T>(text: &str, f: impl FnOnce() -> T) -> T {
        let _g = config::TEST_DIRS.lock().unwrap_or_else(|e| e.into_inner());
        let dir = std::env::temp_dir().join(format!("valerie-phone-test-{}", crate::crypt::hex(&crate::crypt::random::<4>())));
        std::fs::create_dir_all(dir.join("data")).unwrap();
        std::env::set_var("VALERIE_CONFIG_DIR", &dir);
        std::env::set_var("VALERIE_DATA_DIR", dir.join("data"));
        std::fs::write(config::config_path(), text).unwrap();
        let out = f();
        std::env::remove_var("VALERIE_CONFIG_DIR");
        std::env::remove_var("VALERIE_DATA_DIR");
        let _ = std::fs::remove_dir_all(&dir);
        out
    }

    fn change(path: &str, to: &str) -> Change {
        Change { set: path.split('.').map(str::to_string).collect(), to: serde_yaml::from_str(to).unwrap() }
    }

    fn file() -> String {
        std::fs::read_to_string(config::config_path()).unwrap()
    }

    #[test]
    fn one_computer_takes_each_request() {
        with_config("", || {
            let phone = device("phone", vec![ask("r1", 100)], vec![]);
            let (mut a, mut b) = (Desk::default(), Desk::default());
            // Both see it at once and claim it.
            assert_eq!(a.look(&[phone.clone()], &[], true, 101), (vec![], true));
            assert_eq!(b.look(&[phone.clone()], &[], true, 101), (vec![], true));
            // A's push got in first, so B has A's claim in front of it once its own is in.
            let (sent_a, sent_b) = (a.published(102), b.published(102));
            assert_eq!(a.look(&[phone.clone()], &sent_a, true, 102), (vec![Job::Run(ask("r1", 100))], false));
            assert_eq!(b.look(&[phone.clone(), device("a", vec![], sent_a.clone())], &sent_b, true, 102), (vec![], true));
            assert!(b.published(103).is_empty());
            // From here on nothing starts it again, on either of them.
            assert_eq!(a.look(&[phone.clone(), device("b", vec![], sent_b)], &sent_a, true, 103), (vec![], false));
            assert_eq!(b.look(&[phone.clone(), device("a", vec![], sent_a)], &[], true, 103), (vec![], false));
            a.finish("r1", "done", "Smaller.", false, 104);
            assert_eq!(a.look(&[phone], &a.published(104), true, 105), (vec![], false));
        });
    }

    #[test]
    fn leaves_what_it_cannot_do_and_stops_when_told() {
        with_config("", || {
            let mut d = Desk::default();
            let mut r = ask("r1", 100);
            // No AI here, or an old request (someone may play an old file back).
            assert_eq!(d.look(&[device("p", vec![r.clone()], vec![])], &[], false, 101), (vec![], false));
            assert_eq!(d.look(&[device("p", vec![r.clone()], vec![])], &[], true, 100 + WEEK), (vec![], false));
            d.look(&[device("p", vec![r.clone()], vec![])], &[], true, 101);
            assert!(d.hot(102) && !d.hot(101 + HOT_FOR));
            // A claim whose sync failed isn't sent yet, so nothing starts.
            assert_eq!(d.look(&[device("p", vec![r.clone()], vec![])], &[], true, 102), (vec![], false));
            let sent = d.published(102);
            d.look(&[device("p", vec![r.clone()], vec![])], &sent, true, 103);
            assert!(d.working_on("r1"));
            r.cancelled = true;
            assert_eq!(d.look(&[device("p", vec![r], vec![])], &sent, true, 104), (vec![Job::Stop("r1".into())], true));
            assert!(!d.working_on("r1") && d.published(104)[0].state == "cancelled");
        });
    }

    #[test]
    fn changes_only_what_a_phone_may() {
        with_config("# mine\nsearch_engine: x%s\n", || {
            for (path, to) in [("agents.available.x.command", "[sh]"), ("sync.repo", "x"), ("keybindings.F1", "quit"), ("mobile", "{}"), ("mobile.vpn.x", "y"), ("mobile.passwords.face_id", "false"), ("mobile.passwords", "{face_id: false}"), ("spaces.Personal.settings.agents", "{}"), ("spaces", "[]")] {
                assert!(write_changes(&[change("mobile.tour", "false"), change(path, to)]).is_err(), "{path}");
            }
            assert_eq!(file(), "# mine\nsearch_engine: x%s\n");
            // Right setting, wrong value; and a setting that doesn't exist.
            assert!(write_changes(&[change("mobile.space_icons", "99")]).is_err());
            assert!(write_changes(&[change("mobile.bar.colour", "red")]).is_err());
            assert_eq!(file(), "# mine\nsearch_engine: x%s\n");
        });
    }

    #[test]
    fn writes_readable_settings_and_takes_them_back() {
        let start = "# mine\nmobile:\n  # small\n  tour: false\nspaces:\n  - { name: Personal, icon: a }\n  - { name: Work }\n";
        with_config(start, || {
            let mut d = Desk::default();
            let reply = Reply {
                summary: "Done.".into(),
                changes: vec![
                    change("mobile.bar.reload_button", "false"),
                    change("mobile.scripts", r#"[{name: Calm, sites: [reddit.com], css: "a { color: red }\nb { top: 0 }\n"}]"#),
                    change("mobile.buttons", r#"[{name: Up, icon: arrow.up, in: [bar], do: scroll_top}]"#),
                    change("mobile.gestures.shake", "Up"),
                    change("spaces.Work.theme", "forest"),
                    change("spaces.Work.settings.liquid_glass", "true"),
                ],
            };
            d.apply(&ask("r1", 1), &reply, 2).unwrap();
            let t = file();
            assert!(t.starts_with("# mine\nmobile:\n  # small\n  tour: false\n") && t.contains("b { top: 0 }\n") && !t.contains("\\n"), "{t}");
            let c = Config::load().unwrap();
            assert!(!c.mobile.bar.reload_button && c.mobile.scripts[0].css.contains("red") && c.mobile.gestures.shake == "Up");
            assert_eq!(c.spaces.len(), 2);
            assert!(d.published(3)[0].undo);
            d.undo(&Ask { id: "u1".into(), undo: "r1".into(), ..Default::default() }, "r1", 4);
            assert_eq!(file(), start);
            assert!(d.published(5).iter().all(|a| a.state == "done" && !a.undo));

            // Something else changed since: that stays.
            d.apply(&ask("r2", 1), &Reply { summary: "ok".into(), changes: vec![change("mobile.bar.reload_button", "false")] }, 6).unwrap();
            config::set_setting(&["mobile", "tour"], "true").unwrap();
            d.undo(&Ask { id: "u2".into(), undo: "r2".into(), ..Default::default() }, "r2", 7);
            let c = Config::load().unwrap();
            assert!(c.mobile.bar.reload_button && c.mobile.tour);
            // null is the default again.
            write_changes(&[change("mobile.tour", "false")]).unwrap();
            write_changes(&[change("mobile.tour", "null")]).unwrap();
            assert!(Config::load().unwrap().mobile.tour);
        });
        // Settings somebody wrote on one line still take a change.
        with_config("mobile: { tour: false }\n", || {
            write_changes(&[change("mobile.bar.save_button", "false")]).unwrap();
            let c = Config::load().unwrap();
            assert!(!c.mobile.tour && !c.mobile.bar.save_button);
        });
    }

    #[test]
    fn takes_a_color_from_the_phone_once() {
        let start = "# mine\nspaces:\n  - name: Home\n    theme: midnight   # calm\n  - name: Work\n";
        with_config(start, || {
            let color = |set: &str, to: &str, from: &str, at: u64| {
                let c = change(set, to);
                PhoneColor { set: c.set, to: c.to, from: serde_yaml::from_str(from).unwrap(), at }
            };
            let phone = |colors: Vec<PhoneColor>| [DeviceTabs { colors, ..device("p", vec![], vec![]) }];
            let c = Config::load().unwrap();
            let mut d = Desk::default();
            let own = "{ mode: light, background: ['#ffeedd', '#eeddcc'], accent: '#aa5500' }";
            let new = d.colors_to_take(&phone(vec![color("spaces.Home.theme", "forest", "[midnight]", 5), color("spaces.Work.theme", own, "[null]", 6), color("mobile.space.theme", "ocean", "[rose]", 7)]), &c);
            assert_eq!(new.len(), 3);
            write_changes(&new).unwrap();
            let c = Config::load().unwrap();
            assert_eq!((c.theme(c.spaces[0].theme.as_ref()).accent, c.theme(c.spaces[1].theme.as_ref()).accent, c.theme(Some(&c.mobile.space.theme)).accent), ("#5fd39a".into(), "#aa5500".into(), "#4cc2ff".into()));
            assert!(file().starts_with("# mine\n"));
            // Changed back here before the phone looked again: its old pick stays out, a newer one comes in.
            write_changes(&[change("spaces.Home.theme", "midnight")]).unwrap();
            assert!(d.colors_to_take(&phone(vec![color("spaces.Home.theme", "forest", "[midnight]", 5)]), &c).is_empty());
            // Somebody chose another one here meanwhile.
            assert!(d.colors_to_take(&phone(vec![color("spaces.Home.theme", "grape", "[forest]", 8)]), &c).is_empty());
            assert_eq!(d.colors_to_take(&phone(vec![color("spaces.Home.theme", "grape", "[forest, midnight]", 9)]), &c).len(), 1);
            // As the phone writes it.
            let file = r##"{"device":"p","updated":1,"spaces":[],"colors":[5,{"at":30,"from":[null],"set":["spaces","Home","theme"],"to":"x"},{"at":30,"from":[{"accent":"#aa5500","background":["#ffeedd","#eeddcc"],"mode":"light"}],"set":["spaces","Work","theme"],"to":{"accent":"#ffffff","background":["#000000","#111111"],"mode":"dark"}}]}"##;
            assert_eq!(d.colors_to_take(&[serde_json::from_str(file).unwrap()], &c).len(), 1);
            // An icon, and what the Mobile space is called.
            let new = d.colors_to_take(&phone(vec![color("spaces.Home.icon", "🏡", "[null]", 40), color("mobile.space.name", "Pocket", "[Mobile]", 41)]), &c);
            write_changes(&new).unwrap();
            let c = Config::load().unwrap();
            assert_eq!((c.spaces[0].icon.as_deref(), c.mobile.space.name.as_str()), (Some("🏡"), "Pocket"));
            // Nothing else, and nothing that could get out of a style sheet.
            for (set, to) in [("mobile.tour", "false"), ("spaces.Home.name", "x"), ("spaces.Work.icon", "a word that is no icon"), ("mobile.space.name", "home"), ("spaces.Home.theme", "nope"), ("spaces.Home.theme", "{ background: ['red;}'], accent: '#aa5500' }"), ("spaces.Home.theme", "null")] {
                assert!(d.colors_to_take(&phone(vec![color(set, to, "[midnight, true, null, Pocket, Home]", 50)]), &c).is_empty(), "{set} {to}");
            }
        });
    }

    #[test]
    fn one_request_at_a_time_and_none_forever() {
        with_config("", || {
            let phone = device("p", vec![ask("r1", 100), ask("r2", 101)], vec![]);
            let (mut a, mut b) = (Desk::default(), Desk::default());
            a.look(&[phone.clone()], &[], true, 102);
            assert_eq!(a.published(102).iter().map(|x| x.id.as_str()).collect::<Vec<_>>(), ["r1"]);
            let sent = a.published(102);
            a.look(&[phone.clone()], &sent, true, 103);
            // Another computer leaves the second one alone too, and doesn't keep looking.
            let from_a = |x: &Desk| device("a", vec![], x.published(103));
            assert_eq!(b.look(&[phone.clone(), from_a(&a)], &[], true, 103), (vec![], false));
            assert!(!b.hot(103));
            // The first computer went to sleep: its answer is too late before anybody else takes over.
            assert!(!a.too_late("r1", 102 + CLAIM_LASTS - 1) && a.too_late("r1", 102 + CLAIM_LASTS));
            let later = 102 + CLAIM_BLOCKS;
            assert_eq!(b.look(&[phone.clone(), from_a(&a)], &[], true, later), (vec![], true));
            assert_eq!(b.look(&[phone.clone(), from_a(&a)], &b.published(later), true, later + 1), (vec![Job::Run(ask("r1", 100))], false));
            a.finish("r1", "done", "ok", false, 104);
            assert_eq!(a.look(&[phone], &a.published(104), true, 105), (vec![], true));
            assert!(a.published(105).iter().any(|x| x.id == "r2" && x.state == "claimed"));
        });
    }

    #[test]
    fn keeps_what_changed_in_the_meantime() {
        with_config("", || {
            let mut d = Desk::default();
            let button = |n: &str| format!("{{name: {n}, in: [bar], do: reload}}");
            let add = |l: &[&str]| Reply { summary: "ok".into(), changes: vec![change("mobile.buttons", &format!("[{}]", l.iter().map(|n| button(n)).collect::<Vec<_>>().join(", ")))] };
            let c = Config::load().unwrap();
            d.prompt(&c, &ask("r1", 1), 1);
            write_changes(&add(&["Mine"]).changes).unwrap();
            assert!(d.apply(&ask("r1", 1), &add(&["A"]), 2).is_err());
            d.prompt(&c, &ask("r1", 1), 2);
            d.apply(&ask("r1", 1), &add(&["Mine", "A"]), 3).unwrap();
            d.prompt(&c, &ask("r2", 3), 3);
            d.apply(&ask("r2", 3), &add(&["Mine", "A", "B"]), 4).unwrap();
            // Taking back the older one would lose the newer one's button.
            let undo = |id: &str, of: &str| Ask { id: id.into(), undo: of.into(), at: 5, ..Default::default() };
            d.undo(&undo("u1", "r1"), "r1", 5);
            assert_eq!(d.published(5).last().unwrap().state, "failed");
            assert_eq!(Config::load().unwrap().mobile.buttons.len(), 3);
            d.undo(&undo("u2", "r2"), "r2", 6);
            d.undo(&undo("u3", "r1"), "r1", 7);
            assert_eq!(Config::load().unwrap().mobile.buttons.len(), 1);
            // Asked again when there's nothing left to take back: it says so.
            assert_eq!(d.look(&[device("p", vec![undo("u4", "r1")], vec![])], &[], true, 8), (vec![], true));
            assert_eq!(d.published(8).last().unwrap().state, "failed");
        });
    }

    #[test]
    fn leaves_notes_alone() {
        let start = "spaces:\n  # home\n  - name: Personal   # me\n    icon: a\n\n  - name: Work\n    # quiet\n    icon: b\n    settings:\n      search_engine: x%s\ntabs:\n  # a day\n  archive_after_hours: 24\n";
        with_config(start, || {
            write_changes(&[change("spaces.Work.settings.liquid_glass", "true"), change("spaces.Personal.icon", "c")]).unwrap();
            assert_eq!(file(), start.replace("icon: a", "icon: \"c\"").replace("x%s\n", "x%s\n      liquid_glass: true\n"));
        });
        with_config("# mine\nmobile: { tour: false }\n", || {
            write_changes(&[change("mobile.bar.save_button", "false")]).unwrap();
            assert!(file().starts_with("# mine\n") && !Config::load().unwrap().mobile.tour);
            // A theme that wasn't there goes away again.
            let mut d = Desk::default();
            let new = change("themes.sea", "{ background: ['#aabbcc'], accent: '#112233' }");
            d.apply(&ask("r1", 1), &Reply { summary: "ok".into(), changes: vec![new] }, 2).unwrap();
            config::set_setting(&["mobile", "tour"], "true").unwrap();
            d.undo(&Ask { id: "u".into(), undo: "r1".into(), ..Default::default() }, "r1", 3);
            let c = Config::load().unwrap();
            assert!(c.mobile.tour && !c.themes.contains_key("sea"), "{:?}", d.published(3));
        });
    }

    #[test]
    fn reads_an_answer_with_words_around_it() {
        let r = read_reply("Sure {ok}!\n```json\n{\"summary\": \"Gone.\", \"changes\": [{\"set\": [\"mobile\", \"tour\"], \"to\": false}]}\n```").unwrap();
        assert_eq!((r.summary.as_str(), r.changes), ("Gone.", vec![change("mobile.tour", "false")]));
        assert!(read_reply("I can't do that").is_err());
    }

    #[test]
    fn says_what_is_wrong_with_buttons_and_scripts() {
        with_config("", || {
            let mut m = Config::load().unwrap().mobile;
            assert_eq!(problems(&m), Vec::<String>::new());
            m.buttons = serde_yaml::from_str("[{name: A, do: [reload, {open: 'https://x/{url}', in: background}, {script: 'x()'}]}, {name: A, in: [top], do: fly}]").unwrap();
            m.gestures.shake = "Nope".into();
            m.widgets = serde_yaml::from_str("[{name: W}, {name: T, text: hi}]").unwrap();
            m.scripts = serde_yaml::from_str("[{name: S, sites: ['https://x.com'], css: 'a{}'}, {name: E, sites: [x.com]}]").unwrap();
            m.ad_list_downloads = "sometimes".into();
            assert_eq!(problems(&m).len(), 8, "{:#?}", problems(&m));
        });
    }

    /// The phone's list, the one here and the one people read say the same.
    #[test]
    fn the_phone_knows_every_command() {
        let swift = include_str!("../ios/ValerieKit/Sources/ValerieCore/Shortcuts.swift");
        let docs = config::reference(&["mobile", "buttons"]).unwrap().replace('\n', " ");
        for c in PHONE_COMMANDS {
            assert!(swift.contains(&format!("\"{c}\": .")), "{c} in Shortcuts.swift");
            assert!(docs.split(|x: char| !x.is_alphanumeric() && x != '_').any(|w| w == *c), "{c} in default.yaml");
        }
    }

    #[test]
    fn tells_the_ai_what_it_needs() {
        with_config("mobile:\n  tour: false\n", || {
            let a = Ask { about: "the reload button".into(), ..ask("r", 1) };
            let p = Desk::default().prompt(&Config::load().unwrap(), &a, 2);
            for s in ["reload_button: true", "three_finger_tap", "tour: false", "the reload button", "make the bar smaller", "archive_after_hours"] {
                assert!(p.contains(s), "{s}");
            }
            assert!(!p.contains("github_client_id"));
        });
    }
}
