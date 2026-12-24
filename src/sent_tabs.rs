//! Tabs you send from one device to another. The sender writes them in its own (encrypted) sync file, addressed by device
//! id, and the device they're for opens each one once. Nobody writes another device's file, and versions that don't know
//! the fields skip them. The phone has the same in ValerieCore/SentTabs.swift; ios/fixtures/sent-tabs.json keeps them alike.
use crate::command::TabId;
use crate::config::Route;
use crate::state::{State, Tab};
use crate::sync::DeviceTabs;
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::path::{Path, PathBuf};

const WEEK: u64 = 7 * 24 * 3600;
const MOST: usize = 300;
const FULL: &str = "300 sent tabs are waiting already, which is the most. Each makes room after a week";
/// How many ids of tabs that came are remembered: more than ten devices can have in their files. Those that are still in
/// somebody's file never go.
const REMEMBERED: usize = 10 * MOST;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct SentTab {
    pub id: String,
    /// The id of the device it's for.
    pub to: String,
    pub url: String,
    /// Empty when the page has none.
    #[serde(deserialize_with = "or_nothing")]
    pub title: String,
    /// When it was sent, by the sender's clock. Nobody compares it with their own.
    #[serde(deserialize_with = "or_nothing")]
    pub at: u64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct Outgoing {
    tab: SentTab,
    /// When it first was in the sync repo. The week counts from then, so nothing expires before it went up.
    #[serde(default)]
    up: Option<u64>,
}

/// What this computer sent and what it got. It's saved with the tabs, so a tab that came and the note that it did are on
/// disk together, or neither is and it comes again.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Mail {
    #[serde(deserialize_with = "each")]
    out: Vec<Outgoing>,
    #[serde(deserialize_with = "each")]
    got: Vec<String>,
    /// Tabs that came and that you haven't seen yet: those are never archived.
    #[serde(deserialize_with = "each")]
    unseen: Vec<TabId>,
    /// The state was saved by a version that doesn't know this, so the copy beside it counts.
    #[serde(skip)]
    pub missing: bool,
}

/// What can't be read counts as nothing there: it must never cost the tabs or the device beside it.
pub fn or_nothing<'de, D: serde::Deserializer<'de>, T: Default + serde::de::DeserializeOwned>(d: D) -> Result<T, D::Error> {
    Ok(serde_json::from_value(serde_json::Value::deserialize(d)?).unwrap_or_default())
}

/// Reads a list entry by entry: one that can't be read costs only itself.
pub fn each<'de, D: serde::Deserializer<'de>, T: serde::de::DeserializeOwned>(d: D) -> Result<Vec<T>, D::Error> {
    // A list in the place of an entry would pass for its fields in order here, and not on the phone.
    let entries = or_nothing::<D, Vec<serde_json::Value>>(d)?.into_iter().filter(|v| !v.is_array());
    Ok(entries.filter_map(|v| serde_json::from_value(v).ok()).collect())
}

/// Only web pages travel.
pub fn opens(url: &str) -> bool {
    let l = url.to_ascii_lowercase();
    (l.starts_with("http://") || l.starts_with("https://")) && url::Url::parse(url).is_ok_and(|u| u.host_str().is_some_and(|h| !h.is_empty()))
}

/// The title a page has of its own (or you gave it), or nothing.
pub fn title(t: &Tab) -> &str {
    Some(t.display_title()).filter(|w| *w != t.url).unwrap_or("")
}

/// A device that takes tabs.
#[derive(Debug, Clone, PartialEq)]
pub struct Place {
    pub id: String,
    pub name: String,
    /// The name, and when it was heard from last if another has the same: a phone that was installed again leaves such a twin.
    pub label: String,
}

/// The devices that take tabs, the one heard from last first.
pub fn places(devices: &[DeviceTabs], me: &str) -> Vec<Place> {
    let mut d: Vec<&DeviceTabs> = devices.iter().filter(|d| d.takes_tabs && !d.id.is_empty() && d.id != me).collect();
    d.sort_by(|a, b| b.updated.cmp(&a.updated));
    let mut ids = HashSet::new();
    d.retain(|x| ids.insert(&x.id));
    let same = |x: &DeviceTabs| d.iter().filter(|y| y.device.trim().eq_ignore_ascii_case(x.device.trim())).count() > 1;
    d.iter()
        .map(|x| {
            let name = called(&x.device);
            let label = if same(x) { format!("{name} (last heard from {})", crate::ago(x.updated)) } else { name.clone() };
            Place { id: x.id.clone(), name, label }
        })
        .collect()
}

fn called(device: &str) -> String {
    if device.trim().is_empty() { "another device".into() } else { device.trim().into() }
}

/// Where the copy of `Mail` is, beside the state.
fn copy_path(state: &Path) -> PathBuf {
    state.with_file_name("sent-tabs.json")
}

impl Mail {
    /// For a state without this field.
    pub fn missing() -> Mail {
        Mail { missing: true, ..Default::default() }
    }

    /// An older version drops this field when it saves the state (an update can roll back by itself), and then a week of tabs
    /// would open again. So there's a copy, written after the state.
    pub fn save_copy(&self, state: &Path) -> anyhow::Result<()> {
        let (to, words) = (copy_path(state), serde_json::to_vec(self)?);
        if std::fs::read(&to).ok().as_ref() != Some(&words) {
            let tmp = to.with_extension("json.tmp");
            std::fs::write(&tmp, words)?;
            std::fs::rename(tmp, to)?;
        }
        Ok(())
    }

    pub fn read_copy(state: &Path) -> Mail {
        std::fs::read(copy_path(state)).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
    }

    fn is_in(o: &Outgoing, now: u64) -> bool {
        o.up.is_none_or(|t| now.saturating_sub(t) < WEEK)
    }

    /// Puts a page in the next file, or says why not. The same page to the same device within ten seconds is a second tap, not
    /// a second tab. When it's full it takes no more: nobody knows whether the oldest has come yet.
    pub fn send(&mut self, url: &str, title: &str, to: &str, now: u64) -> Result<(), &'static str> {
        if !opens(url) || to.is_empty() {
            return Err("Only web pages can go to another device");
        }
        if self.out.iter().any(|o| o.tab.to == to && o.tab.url == url && now.abs_diff(o.tab.at) < 10) {
            return Ok(());
        }
        self.out.retain(|o| Mail::is_in(o, now));
        if self.out.len() >= MOST {
            return Err(FULL);
        }
        let id = crate::crypt::hex(&crate::crypt::random::<8>());
        self.out.push(Outgoing { tab: SentTab { id, to: to.into(), url: url.into(), title: title.chars().take(300).collect(), at: now }, up: None });
        Ok(())
    }

    /// What this computer's file says.
    pub fn outgoing(&self, now: u64) -> Vec<SentTab> {
        self.out.iter().filter(|o| Mail::is_in(o, now)).map(|o| o.tab.clone()).collect()
    }

    /// These are in the repo now. What has been there for a week goes.
    pub fn uploaded(&mut self, sent: &[SentTab], now: u64) {
        for o in &mut self.out {
            if o.up.is_none() && sent.iter().any(|s| s.id == o.tab.id) {
                o.up = Some(now);
            }
        }
        self.out.retain(|o| Mail::is_in(o, now));
    }

    /// What's for this computer and hasn't come before, with the sender's name.
    fn take(&mut self, devices: &[DeviceTabs], me: &str) -> Vec<(String, SentTab)> {
        let here: Vec<(&DeviceTabs, &SentTab)> =
            devices.iter().filter(|d| d.id != me).flat_map(|d| d.sent.iter().map(move |t| (d, t))).filter(|(_, t)| t.to == me && !t.id.is_empty() && opens(&t.url)).collect();
        let mut new = Vec::new();
        let mut known: HashSet<String> = self.got.iter().cloned().collect();
        for (d, t) in &here {
            if known.insert(t.id.clone()) {
                self.got.push(t.id.clone());
                new.push((d.device.clone(), (*t).clone()));
            }
        }
        let there: HashSet<&str> = here.iter().map(|(_, t)| t.id.as_str()).collect();
        let mut extra = self.got.len().saturating_sub(REMEMBERED);
        self.got.retain(|id| {
            let goes = extra > 0 && !there.contains(id.as_str());
            extra -= usize::from(goes);
            !goes
        });
        new
    }
}

impl State {
    /// Opens what other devices sent here, behind the page: in the space that `routes` name for it, or the one you're in.
    /// Nothing loads until you go to it. Returns each sender's name with its tab.
    pub fn receive_tabs(&mut self, devices: &[DeviceTabs], me: &str, routes: &[Route], at_top: bool) -> Vec<(String, TabId)> {
        if self.active_space >= self.spaces.len() {
            return Vec::new();
        }
        let new = self.mail.take(devices, me);
        new.into_iter()
            .map(|(from, t)| {
                let space = crate::routing::route(routes, &t.url).and_then(|s| self.space_index(s)).unwrap_or(self.active_space);
                let id = self.add_tab(space, &t.url, at_top);
                if let Some(tab) = self.tabs.get_mut(&id) {
                    tab.title = t.title.chars().take(300).collect();
                }
                self.mail.unseen.push(id);
                (from, id)
            })
            .collect()
    }

    /// You're looking at the space you're in: what came there is seen, and from now on it ages like any other tab.
    pub fn see_arrived(&mut self, now: u64) -> bool {
        let before = self.mail.unseen.len();
        for id in std::mem::take(&mut self.mail.unseen) {
            match self.spaces.iter().position(|s| s.today.contains(&id)) {
                Some(i) if i != self.active_space => self.mail.unseen.push(id),
                Some(_) => {
                    if let Some(t) = self.tabs.get_mut(&id) {
                        t.last_active = now;
                    }
                }
                None => {}
            }
        }
        self.mail.unseen.len() != before
    }

    /// Today tabs that nobody used for this many seconds, to archive. Not the ones on screen, nor what came from another
    /// device and wasn't seen yet.
    pub fn old_tabs(&self, secs: u64, now: u64) -> Vec<TabId> {
        self.spaces
            .iter()
            .flat_map(|s| s.today.iter().copied().filter(|id| !s.active.is_some_and(|a| a == *id || s.splits.iter().any(|g| g.contains(&a) && g.contains(id)))))
            .filter(|id| !self.mail.unseen.contains(id))
            .filter(|id| self.tabs.get(id).is_some_and(|tab| !tab.playing && now.saturating_sub(tab.last_active) > secs))
            .collect()
    }
}

/// What to say about tabs that came: "Tab from iPhone". It's logged and shown in the page you're on, so it never names the tab.
pub fn news(came: &[(String, TabId)]) -> Option<String> {
    let (from, _) = came.last()?;
    if came.len() == 1 {
        return Some(format!("Tab from {}", called(from)));
    }
    let who = if came.iter().all(|(f, _)| f == from) { called(from) } else { "your other devices".into() };
    Some(format!("{} tabs from {who}", came.len()))
}

/// The second line of the system's notification: the page's title if one tab came and it has one.
pub fn details(state: &State, came: &[(String, TabId)]) -> String {
    let only = if let [(_, id)] = came { state.tabs.get(id).map(title) } else { None };
    only.filter(|t| !t.is_empty()).unwrap_or("Click to open it").into()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::state::Space;

    const DAY: u64 = 24 * 3600;

    /// A computer and the sync repo, as one sync after another leaves them.
    struct Mac {
        id: &'static str,
        name: String,
        state: State,
        /// How far its clock is off.
        off: i64,
    }

    impl Mac {
        fn new(id: &'static str, off: i64) -> Mac {
            let mut state = State::default();
            state.spaces.push(Space { name: "Personal".into(), ..Default::default() });
            Mac { id, name: id.to_uppercase(), state, off }
        }

        fn clock(&self, t: u64) -> u64 {
            t.saturating_add_signed(self.off)
        }

        fn send(&mut self, page: &str, to: &str, t: u64) {
            let now = self.clock(t);
            self.state.mail.send(&format!("https://{page}.example.com/"), page, to, now).unwrap();
        }

        /// What `start_sync` and `SyncDone` do. `answered`: it hears that its file went up.
        fn sync(&mut self, repo: &mut Vec<DeviceTabs>, t: u64, answered: bool) -> usize {
            let now = self.clock(t);
            let sent = self.state.mail.outgoing(now);
            let mut file = crate::sync::DeviceTabs { device: self.name.clone(), id: self.id.into(), updated: now, takes_tabs: true, ..Default::default() };
            file.sent = sent.clone();
            // Through the words of the file, as it travels.
            let file: DeviceTabs = serde_json::from_slice(&serde_json::to_vec(&file).unwrap()).unwrap();
            repo.retain(|d| d.id != self.id);
            repo.push(file);
            if !answered {
                return 0;
            }
            self.state.mail.uploaded(&sent, now);
            let others: Vec<DeviceTabs> = repo.iter().filter(|d| d.id != self.id).cloned().collect();
            self.state.receive_tabs(&others, self.id, &[], true).len()
        }

        /// Valerie closes and opens again with what was on disk.
        fn restart(&mut self) {
            self.state = serde_json::from_slice(&serde_json::to_vec(&self.state).unwrap()).unwrap();
        }

        fn pages(&self) -> Vec<String> {
            let mut p: Vec<String> = self.state.spaces[0].today.iter().map(|id| self.state.tabs[id].title.clone()).collect();
            p.sort();
            p
        }
    }

    #[test]
    fn each_tab_comes_once_and_only_where_it_was_sent() {
        let (mut a, mut b, mut c) = (Mac::new("a", 0), Mac::new("b", 0), Mac::new("c", 0));
        let mut repo = Vec::new();
        // b is off for days; a sends, renames itself, and goes away.
        a.send("one", "b", 100);
        a.send("one", "b", 103);
        a.sync(&mut repo, 110, true);
        a.name = "Desk".into();
        a.send("two", "b", 3 * DAY);
        a.sync(&mut repo, 3 * DAY, true);
        assert_eq!(c.sync(&mut repo, 4 * DAY, true), 0);
        assert_eq!(b.sync(&mut repo, 5 * DAY, true), 2);
        assert_eq!(b.pages(), ["one", "two"], "a second tap is no second tab");
        for t in 0..3 {
            b.restart();
            assert_eq!(b.sync(&mut repo, 5 * DAY + t, true), 0, "it came before");
        }
        // The same page again later is meant.
        a.send("one", "b", 6 * DAY);
        a.sync(&mut repo, 6 * DAY, true);
        assert_eq!(b.sync(&mut repo, 6 * DAY + 1, true), 1);
        assert!(a.pages().is_empty() && c.pages().is_empty());
        // Its file is out of sight for a while, or a's device is removed: nothing comes twice.
        let kept = repo.clone();
        repo.retain(|d| d.id != "a");
        assert_eq!(b.sync(&mut repo, 7 * DAY, true), 0);
        repo = kept;
        assert_eq!(b.sync(&mut repo, 7 * DAY, true), 0);
    }

    #[test]
    fn a_restart_between_opening_and_saving_costs_nothing() {
        let (mut a, mut b) = (Mac::new("a", 0), Mac::new("b", 0));
        let mut repo = Vec::new();
        a.send("one", "b", 100);
        a.sync(&mut repo, 100, true);
        let disk = serde_json::to_vec(&b.state).unwrap();
        assert_eq!(b.sync(&mut repo, 101, true), 1);
        // The app stopped before anything was written: tab and note are both gone, so it comes again, once.
        b.state = serde_json::from_slice(&disk).unwrap();
        assert_eq!(b.sync(&mut repo, 102, true), 1);
        b.restart();
        assert_eq!(b.sync(&mut repo, 103, true), 0);
        assert_eq!(b.pages(), ["one"]);
    }

    #[test]
    fn clocks_dont_matter_and_the_week_starts_when_it_went_up() {
        for (x, y) in [(0, 0), (400 * DAY as i64, 0), (0, 400 * DAY as i64), (-(400 * DAY as i64), 3600)] {
            let (mut a, mut b) = (Mac::new("a", x), Mac::new("b", y));
            let (mut repo, t) = (Vec::new(), 500 * DAY);
            a.send("one", "b", t);
            // Offline for ten days, and then it doesn't hear that it went up.
            a.restart();
            a.sync(&mut repo, t + 10 * DAY, false);
            a.sync(&mut repo, t + 10 * DAY + 60, true);
            assert_eq!(b.sync(&mut repo, t + 16 * DAY, true), 1, "{x} {y}");
            a.sync(&mut repo, t + 18 * DAY, true);
            assert!(repo.iter().all(|d| d.sent.is_empty()), "a week in the repo is enough");
            assert_eq!(a.state.mail.out.len(), 0);
        }
    }

    #[test]
    fn keeps_to_its_limits() {
        let mut a = Mac::new("a", 0);
        for i in 0..MOST as u64 {
            a.send(&format!("p{i}"), "b", i);
        }
        // Full: it says so, and nothing that may not have come yet makes room.
        let more = |a: &mut Mac, t: u64| a.state.mail.send("https://more.example.com/", "more", "b", t);
        assert_eq!(more(&mut a, MOST as u64), Err(FULL));
        assert!(FULL.contains(&MOST.to_string()));
        let out = a.state.mail.outgoing(MOST as u64);
        assert_eq!((out.len(), out[0].title.as_str()), (MOST, "p0"));
        a.sync(&mut Vec::new(), 1000, true);
        assert_eq!(more(&mut a, 1000 + WEEK - 1), Err(FULL));
        assert_eq!(more(&mut a, 1000 + WEEK), Ok(()), "a week in the repo makes room");
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "valerie://page/history", "about:blank", "https://", "data:text/html,x", ""] {
            assert!(a.state.mail.send(bad, "", "b", 1).is_err(), "{bad}");
        }
        // Ids that are still in a file are never forgotten, whatever else came since.
        let mut m = Mail::default();
        let from = |ids: std::ops::Range<usize>| DeviceTabs {
            id: "a".into(),
            sent: ids.map(|i| SentTab { id: i.to_string(), to: "b".into(), url: "https://x.example".into(), ..Default::default() }).collect(),
            ..Default::default()
        };
        let old = from(0..MOST);
        assert_eq!(m.take(&[old.clone()], "b").len(), MOST);
        for n in 1..40 {
            assert_eq!(m.take(&[old.clone(), DeviceTabs { id: "c".into(), ..from(n * MOST..(n + 1) * MOST) }], "b").len(), MOST);
        }
        assert!(m.got.len() <= REMEMBERED);
        assert!(m.take(&[old], "b").is_empty());
    }

    #[test]
    fn what_cant_be_read_costs_nothing_else() {
        let s: State = serde_json::from_str(r#"{ "spaces": [{ "name": "Personal" }], "mail": { "out": 7 } }"#).unwrap();
        assert_eq!((s.spaces.len(), s.mail), (1, Mail::default()));
        let d: DeviceTabs = serde_json::from_str(r#"{ "device": "iPhone", "updated": 1, "spaces": [], "sent": "later", "takes_tabs": [] }"#).unwrap();
        assert!(d.sent.is_empty() && !d.takes_tabs);
        // Each part and each entry by itself.
        let m = |words: &str| serde_json::from_str::<Mail>(words).unwrap();
        assert_eq!(m(r#"{ "out": 7, "got": ["a", 1, null, "b"], "unseen": {} }"#).got, ["a", "b"]);
        let m = m(r#"{ "out": [1, {}, { "tab": { "id": "x", "to": "b", "url": "https://x.example/" }, "up": 5 }], "got": "all", "unseen": [4, "five"] }"#);
        assert_eq!((m.out.len(), m.out[0].tab.id.as_str(), m.out[0].up, m.got.len(), m.unseen), (1, "x", Some(5), 0, vec![4]));
    }

    #[test]
    fn an_older_version_in_between_opens_nothing_again() {
        let dir = std::env::temp_dir().join(format!("valerie-mail-{}", crate::crypt::hex(&crate::crypt::random::<6>())));
        let file = dir.join("state.json");
        let (mut a, mut b) = (Mac::new("a", 0), Mac::new("b", 0));
        let mut repo = Vec::new();
        a.send("one", "b", 100);
        a.sync(&mut repo, 100, true);
        assert_eq!(b.sync(&mut repo, 101, true), 1);
        b.send("back", "a", 102);
        b.state.save(&file).unwrap();
        let known = b.state.mail.clone();
        // The older version saves what it knows.
        let mut old = serde_json::to_value(&b.state).unwrap();
        old.as_object_mut().unwrap().remove("mail");
        std::fs::write(&file, old.to_string()).unwrap();
        b.state = State::load(&file);
        assert_eq!(b.state.mail, known);
        assert_eq!(b.sync(&mut repo, 103, true), 0);
        assert_eq!(b.pages(), ["one"]);
        // A state that has the field wins, whatever the copy says, and one that can't be read starts without either.
        std::fs::write(&file, r#"{ "mail": { "got": ["z"] } }"#).unwrap();
        assert_eq!(State::load(&file).mail.got, ["z"]);
        std::fs::write(&file, "{").unwrap();
        assert_eq!(State::load(&file).mail, Mail::default());
        // No copy, or a broken one: as if nothing had come.
        std::fs::write(&file, "{}").unwrap();
        std::fs::write(dir.join("sent-tabs.json"), "?").unwrap();
        assert_eq!(State::load(&file).mail, Mail::default());
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn what_came_isnt_archived_before_you_saw_it() {
        let (mut a, mut b) = (Mac::new("a", 0), Mac::new("b", 0));
        b.state.spaces.push(Space { name: "Work".into(), ..Default::default() });
        let mut repo = Vec::new();
        a.send("one", "b", 100);
        a.sync(&mut repo, 100, true);
        assert_eq!(b.sync(&mut repo, 101, true), 1);
        let (came, now) = (b.state.spaces[0].today[0], crate::state::now());
        let other = b.state.add_tab(0, "https://other.example/", true);
        b.restart();
        assert_eq!(b.state.old_tabs(DAY, now + 9 * DAY), [other]);
        // You're in another space, so it's still news.
        b.state.active_space = 1;
        assert!(!b.state.see_arrived(now + 9 * DAY));
        assert_eq!(b.state.old_tabs(DAY, now + 9 * DAY), [other]);
        b.state.active_space = 0;
        assert!(b.state.see_arrived(now + 9 * DAY));
        assert_eq!(b.state.old_tabs(DAY, now + 9 * DAY), [other], "its day starts now");
        assert_eq!(b.state.old_tabs(DAY, now + 11 * DAY).len(), 2);
        assert!(!b.state.see_arrived(now + 11 * DAY) && b.state.tabs[&came].last_active == now + 9 * DAY);
    }

    #[test]
    fn devices_with_the_same_name_are_told_apart() {
        let now = crate::state::now();
        let d = |id: &str, name: &str, ago: u64| DeviceTabs { id: id.into(), device: name.into(), updated: now - ago, takes_tabs: true, ..Default::default() };
        let all = [d("old", "iPhone", 40 * DAY + 60), d("m", "Mac", 5), d("new", "iphone ", 180), d("me", "Mac", 0), d("n", "", 9 * DAY)];
        let p = places(&all, "me");
        assert_eq!(p.iter().map(|p| p.id.as_str()).collect::<Vec<_>>(), ["m", "new", "n", "old"]);
        assert_eq!(p.iter().map(|p| p.label.as_str()).collect::<Vec<_>>(), ["Mac", "iphone (last heard from 3m ago)", "another device", "iPhone (last heard from 40d ago)"]);
    }

    #[test]
    fn opens_where_the_routes_say() {
        let mut s: State = serde_json::from_str(r#"{ "spaces": [{ "name": "Personal" }, { "name": "Work" }] }"#).unwrap();
        let sent = vec![
            SentTab { id: "1".into(), to: "b".into(), url: "https://github.com/x".into(), title: "Code".into(), at: 1 },
            SentTab { id: "2".into(), to: "b".into(), url: "https://news.example".into(), title: "".into(), at: 1 },
        ];
        let d = DeviceTabs { id: "a".into(), device: "iPhone".into(), sent, ..Default::default() };
        let came = s.receive_tabs(&[d], "b", &[Route { pattern: "github.com".into(), space: "Work".into() }], true);
        assert_eq!((s.spaces[0].today.len(), s.spaces[1].today.len(), s.active_tab()), (1, 1, None));
        // What's logged and shown in a page names neither title nor address; the system's notification may have the title.
        assert_eq!(news(&came).unwrap(), "2 tabs from iPhone");
        assert_eq!(came.iter().map(|c| news(std::slice::from_ref(c)).unwrap()).collect::<Vec<_>>(), ["Tab from iPhone"; 2]);
        assert_eq!([&came[..1], &came[1..], &came[..]].map(|c| details(&s, c)), ["Code", "Click to open it", "Click to open it"]);
        assert!(news(&[]).is_none());
        // And a page without a title goes without one.
        assert_eq!([0, 1].map(|i| title(&s.tabs[&came[i].1])), ["Code", ""]);
        let named = Tab { url: "https://x.example/".into(), title: "https://x.example/".into(), ..Default::default() };
        assert_eq!((title(&named), title(&Tab { custom_title: Some("Mine".into()), ..named.clone() })), ("", "Mine"));
    }
}
//! Tabs you send from one device to another. The sender writes them in its own (encrypted) sync file, addressed by device
//! id, and the device they're for opens each one once. Nobody writes another device's file, and versions that don't know
//! the fields skip them. The phone has the same in ValerieCore/SentTabs.swift; ios/fixtures/sent-tabs.json keeps them alike.
use crate::command::TabId;
use crate::config::Route;
use crate::state::{State, Tab};
use crate::sync::DeviceTabs;
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::path::{Path, PathBuf};

const WEEK: u64 = 7 * 24 * 3600;
const MOST: usize = 300;
const FULL: &str = "300 sent tabs are waiting already, which is the most. Each makes room after a week";
/// How many ids of tabs that came are remembered: more than ten devices can have in their files. Those that are still in
/// somebody's file never go.
const REMEMBERED: usize = 10 * MOST;

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct SentTab {
    pub id: String,
    /// The id of the device it's for.
    pub to: String,
    pub url: String,
    /// Empty when the page has none.
    #[serde(deserialize_with = "or_nothing")]
    pub title: String,
    /// When it was sent, by the sender's clock. Nobody compares it with their own.
    #[serde(deserialize_with = "or_nothing")]
    pub at: u64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct Outgoing {
    tab: SentTab,
    /// When it first was in the sync repo. The week counts from then, so nothing expires before it went up.
    #[serde(default)]
    up: Option<u64>,
}

/// What this computer sent and what it got. It's saved with the tabs, so a tab that came and the note that it did are on
/// disk together, or neither is and it comes again.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Mail {
    #[serde(deserialize_with = "each")]
    out: Vec<Outgoing>,
    #[serde(deserialize_with = "each")]
    got: Vec<String>,
    /// Tabs that came and that you haven't seen yet: those are never archived.
    #[serde(deserialize_with = "each")]
    unseen: Vec<TabId>,
    /// The state was saved by a version that doesn't know this, so the copy beside it counts.
    #[serde(skip)]
    pub missing: bool,
}

/// What can't be read counts as nothing there: it must never cost the tabs or the device beside it.
pub fn or_nothing<'de, D: serde::Deserializer<'de>, T: Default + serde::de::DeserializeOwned>(d: D) -> Result<T, D::Error> {
    Ok(serde_json::from_value(serde_json::Value::deserialize(d)?).unwrap_or_default())
}

/// Reads a list entry by entry: one that can't be read costs only itself.
pub fn each<'de, D: serde::Deserializer<'de>, T: serde::de::DeserializeOwned>(d: D) -> Result<Vec<T>, D::Error> {
    // A list in the place of an entry would pass for its fields in order here, and not on the phone.
    let entries = or_nothing::<D, Vec<serde_json::Value>>(d)?.into_iter().filter(|v| !v.is_array());
    Ok(entries.filter_map(|v| serde_json::from_value(v).ok()).collect())
}

/// Only web pages travel.
pub fn opens(url: &str) -> bool {
    let l = url.to_ascii_lowercase();
    (l.starts_with("http://") || l.starts_with("https://")) && url::Url::parse(url).is_ok_and(|u| u.host_str().is_some_and(|h| !h.is_empty()))
}

/// The title a page has of its own (or you gave it), or nothing.
pub fn title(t: &Tab) -> &str {
    Some(t.display_title()).filter(|w| *w != t.url).unwrap_or("")
}

/// A device that takes tabs.
#[derive(Debug, Clone, PartialEq)]
pub struct Place {
    pub id: String,
    pub name: String,
    /// The name, and when it was heard from last if another has the same: a phone that was installed again leaves such a twin.
    pub label: String,
}

/// The devices that take tabs, the one heard from last first.
pub fn places(devices: &[DeviceTabs], me: &str) -> Vec<Place> {
    let mut d: Vec<&DeviceTabs> = devices.iter().filter(|d| d.takes_tabs && !d.id.is_empty() && d.id != me).collect();
    d.sort_by(|a, b| b.updated.cmp(&a.updated));
    let mut ids = HashSet::new();
    d.retain(|x| ids.insert(&x.id));
    let same = |x: &DeviceTabs| d.iter().filter(|y| y.device.trim().eq_ignore_ascii_case(x.device.trim())).count() > 1;
    d.iter()
        .map(|x| {
            let name = called(&x.device);
            let label = if same(x) { format!("{name} (last heard from {})", crate::ago(x.updated)) } else { name.clone() };
            Place { id: x.id.clone(), name, label }
        })
        .collect()
}

fn called(device: &str) -> String {
    if device.trim().is_empty() { "another device".into() } else { device.trim().into() }
}

/// Where the copy of `Mail` is, beside the state.
fn copy_path(state: &Path) -> PathBuf {
    state.with_file_name("sent-tabs.json")
}

impl Mail {
    /// For a state without this field.
    pub fn missing() -> Mail {
        Mail { missing: true, ..Default::default() }
    }

    /// An older version drops this field when it saves the state (an update can roll back by itself), and then a week of tabs
    /// would open again. So there's a copy, written after the state.
    pub fn save_copy(&self, state: &Path) -> anyhow::Result<()> {
        let (to, words) = (copy_path(state), serde_json::to_vec(self)?);
        if std::fs::read(&to).ok().as_ref() != Some(&words) {
            let tmp = to.with_extension("json.tmp");
            std::fs::write(&tmp, words)?;
            std::fs::rename(tmp, to)?;
        }
        Ok(())
    }

    pub fn read_copy(state: &Path) -> Mail {
        std::fs::read(copy_path(state)).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
    }

    fn is_in(o: &Outgoing, now: u64) -> bool {
        o.up.is_none_or(|t| now.saturating_sub(t) < WEEK)
    }

    /// Puts a page in the next file, or says why not. The same page to the same device within ten seconds is a second tap, not
    /// a second tab. When it's full it takes no more: nobody knows whether the oldest has come yet.
    pub fn send(&mut self, url: &str, title: &str, to: &str, now: u64) -> Result<(), &'static str> {
        if !opens(url) || to.is_empty() {
            return Err("Only web pages can go to another device");
        }
        if self.out.iter().any(|o| o.tab.to == to && o.tab.url == url && now.abs_diff(o.tab.at) < 10) {
            return Ok(());
        }
        self.out.retain(|o| Mail::is_in(o, now));
        if self.out.len() >= MOST {
            return Err(FULL);
        }
        let id = crate::crypt::hex(&crate::crypt::random::<8>());
        self.out.push(Outgoing { tab: SentTab { id, to: to.into(), url: url.into(), title: title.chars().take(300).collect(), at: now }, up: None });
        Ok(())
    }

    /// What this computer's file says.
    pub fn outgoing(&self, now: u64) -> Vec<SentTab> {
        self.out.iter().filter(|o| Mail::is_in(o, now)).map(|o| o.tab.clone()).collect()
    }

    /// These are in the repo now. What has been there for a week goes.
    pub fn uploaded(&mut self, sent: &[SentTab], now: u64) {
        for o in &mut self.out {
            if o.up.is_none() && sent.iter().any(|s| s.id == o.tab.id) {
                o.up = Some(now);
            }
        }
        self.out.retain(|o| Mail::is_in(o, now));
    }

    /// What's for this computer and hasn't come before, with the sender's name.
    fn take(&mut self, devices: &[DeviceTabs], me: &str) -> Vec<(String, SentTab)> {
        let here: Vec<(&DeviceTabs, &SentTab)> =
            devices.iter().filter(|d| d.id != me).flat_map(|d| d.sent.iter().map(move |t| (d, t))).filter(|(_, t)| t.to == me && !t.id.is_empty() && opens(&t.url)).collect();
        let mut new = Vec::new();
        let mut known: HashSet<String> = self.got.iter().cloned().collect();
        for (d, t) in &here {
            if known.insert(t.id.clone()) {
                self.got.push(t.id.clone());
                new.push((d.device.clone(), (*t).clone()));
            }
        }
        let there: HashSet<&str> = here.iter().map(|(_, t)| t.id.as_str()).collect();
        let mut extra = self.got.len().saturating_sub(REMEMBERED);
        self.got.retain(|id| {
            let goes = extra > 0 && !there.contains(id.as_str());
            extra -= usize::from(goes);
            !goes
        });
        new
    }
}

impl State {
    /// Opens what other devices sent here, behind the page: in the space that `routes` name for it, or the one you're in.
    /// Nothing loads until you go to it. Returns each sender's name with its tab.
    pub fn receive_tabs(&mut self, devices: &[DeviceTabs], me: &str, routes: &[Route], at_top: bool) -> Vec<(String, TabId)> {
        if self.active_space >= self.spaces.len() {
            return Vec::new();
        }
        let new = self.mail.take(devices, me);
        new.into_iter()
            .map(|(from, t)| {
                let space = crate::routing::route(routes, &t.url).and_then(|s| self.space_index(s)).unwrap_or(self.active_space);
                let id = self.add_tab(space, &t.url, at_top);
                if let Some(tab) = self.tabs.get_mut(&id) {
                    tab.title = t.title.chars().take(300).collect();
                }
                self.mail.unseen.push(id);
                (from, id)
            })
            .collect()
    }

    /// You're looking at the space you're in: what came there is seen, and from now on it ages like any other tab.
    pub fn see_arrived(&mut self, now: u64) -> bool {
        let before = self.mail.unseen.len();
        for id in std::mem::take(&mut self.mail.unseen) {
            match self.spaces.iter().position(|s| s.today.contains(&id)) {
                Some(i) if i != self.active_space => self.mail.unseen.push(id),
                Some(_) => {
                    if let Some(t) = self.tabs.get_mut(&id) {
                        t.last_active = now;
                    }
                }
                None => {}
            }
        }
        self.mail.unseen.len() != before
    }

    /// Today tabs that nobody used for this many seconds, to archive. Not the ones on screen, nor what came from another
    /// device and wasn't seen yet.
    pub fn old_tabs(&self, secs: u64, now: u64) -> Vec<TabId> {
        self.spaces
            .iter()
            .flat_map(|s| s.today.iter().copied().filter(|id| !s.active.is_some_and(|a| a == *id || s.splits.iter().any(|g| g.contains(&a) && g.contains(id)))))
            .filter(|id| !self.mail.unseen.contains(id))
            .filter(|id| self.tabs.get(id).is_some_and(|tab| !tab.playing && now.saturating_sub(tab.last_active) > secs))
            .collect()
    }
}

/// What to say about tabs that came: "Tab from iPhone". It's logged and shown in the page you're on, so it never names the tab.
pub fn news(came: &[(String, TabId)]) -> Option<String> {
    let (from, _) = came.last()?;
    if came.len() == 1 {
        return Some(format!("Tab from {}", called(from)));
    }
    let who = if came.iter().all(|(f, _)| f == from) { called(from) } else { "your other devices".into() };
    Some(format!("{} tabs from {who}", came.len()))
}

/// The second line of the system's notification: the page's title if one tab came and it has one.
pub fn details(state: &State, came: &[(String, TabId)]) -> String {
    let only = if let [(_, id)] = came { state.tabs.get(id).map(title) } else { None };
    only.filter(|t| !t.is_empty()).unwrap_or("Click to open it").into()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::state::Space;

    const DAY: u64 = 24 * 3600;

    /// A computer and the sync repo, as one sync after another leaves them.
    struct Mac {
        id: &'static str,
        name: String,
        state: State,
        /// How far its clock is off.
        off: i64,
    }

    impl Mac {
        fn new(id: &'static str, off: i64) -> Mac {
            let mut state = State::default();
            state.spaces.push(Space { name: "Personal".into(), ..Default::default() });
            Mac { id, name: id.to_uppercase(), state, off }
        }

        fn clock(&self, t: u64) -> u64 {
            t.saturating_add_signed(self.off)
        }

        fn send(&mut self, page: &str, to: &str, t: u64) {
            let now = self.clock(t);
            self.state.mail.send(&format!("https://{page}.example.com/"), page, to, now).unwrap();
        }

        /// What `start_sync` and `SyncDone` do. `answered`: it hears that its file went up.
        fn sync(&mut self, repo: &mut Vec<DeviceTabs>, t: u64, answered: bool) -> usize {
            let now = self.clock(t);
            let sent = self.state.mail.outgoing(now);
            let mut file = crate::sync::DeviceTabs { device: self.name.clone(), id: self.id.into(), updated: now, takes_tabs: true, ..Default::default() };
            file.sent = sent.clone();
            // Through the words of the file, as it travels.
            let file: DeviceTabs = serde_json::from_slice(&serde_json::to_vec(&file).unwrap()).unwrap();
            repo.retain(|d| d.id != self.id);
            repo.push(file);
            if !answered {
                return 0;
            }
            self.state.mail.uploaded(&sent, now);
            let others: Vec<DeviceTabs> = repo.iter().filter(|d| d.id != self.id).cloned().collect();
            self.state.receive_tabs(&others, self.id, &[], true).len()
        }

        /// Valerie closes and opens again with what was on disk.
        fn restart(&mut self) {
            self.state = serde_json::from_slice(&serde_json::to_vec(&self.state).unwrap()).unwrap();
        }

        fn pages(&self) -> Vec<String> {
            let mut p: Vec<String> = self.state.spaces[0].today.iter().map(|id| self.state.tabs[id].title.clone()).collect();
            p.sort();
            p
        }
    }

    #[test]
    fn each_tab_comes_once_and_only_where_it_was_sent() {
        let (mut a, mut b, mut c) = (Mac::new("a", 0), Mac::new("b", 0), Mac::new("c", 0));
        let mut repo = Vec::new();
        // b is off for days; a sends, renames itself, and goes away.
        a.send("one", "b", 100);
        a.send("one", "b", 103);
        a.sync(&mut repo, 110, true);
        a.name = "Desk".into();
        a.send("two", "b", 3 * DAY);
        a.sync(&mut repo, 3 * DAY, true);
        assert_eq!(c.sync(&mut repo, 4 * DAY, true), 0);
        assert_eq!(b.sync(&mut repo, 5 * DAY, true), 2);
        assert_eq!(b.pages(), ["one", "two"], "a second tap is no second tab");
        for t in 0..3 {
            b.restart();
            assert_eq!(b.sync(&mut repo, 5 * DAY + t, true), 0, "it came before");
        }
        // The same page again later is meant.
        a.send("one", "b", 6 * DAY);
        a.sync(&mut repo, 6 * DAY, true);
        assert_eq!(b.sync(&mut repo, 6 * DAY + 1, true), 1);
        assert!(a.pages().is_empty() && c.pages().is_empty());
        // Its file is out of sight for a while, or a's device is removed: nothing comes twice.
        let kept = repo.clone();
        repo.retain(|d| d.id != "a");
        assert_eq!(b.sync(&mut repo, 7 * DAY, true), 0);
        repo = kept;
        assert_eq!(b.sync(&mut repo, 7 * DAY, true), 0);
    }

    #[test]
    fn a_restart_between_opening_and_saving_costs_nothing() {
        let (mut a, mut b) = (Mac::new("a", 0), Mac::new("b", 0));
        let mut repo = Vec::new();
        a.send("one", "b", 100);
        a.sync(&mut repo, 100, true);
        let disk = serde_json::to_vec(&b.state).unwrap();
        assert_eq!(b.sync(&mut repo, 101, true), 1);
        // The app stopped before anything was written: tab and note are both gone, so it comes again, once.
        b.state = serde_json::from_slice(&disk).unwrap();
        assert_eq!(b.sync(&mut repo, 102, true), 1);
        b.restart();
        assert_eq!(b.sync(&mut repo, 103, true), 0);
        assert_eq!(b.pages(), ["one"]);
    }

    #[test]
    fn clocks_dont_matter_and_the_week_starts_when_it_went_up() {
        for (x, y) in [(0, 0), (400 * DAY as i64, 0), (0, 400 * DAY as i64), (-(400 * DAY as i64), 3600)] {
            let (mut a, mut b) = (Mac::new("a", x), Mac::new("b", y));
            let (mut repo, t) = (Vec::new(), 500 * DAY);
            a.send("one", "b", t);
            // Offline for ten days, and then it doesn't hear that it went up.
            a.restart();
            a.sync(&mut repo, t + 10 * DAY, false);
            a.sync(&mut repo, t + 10 * DAY + 60, true);
            assert_eq!(b.sync(&mut repo, t + 16 * DAY, true), 1, "{x} {y}");
            a.sync(&mut repo, t + 18 * DAY, true);
            assert!(repo.iter().all(|d| d.sent.is_empty()), "a week in the repo is enough");
            assert_eq!(a.state.mail.out.len(), 0);
        }
    }

    #[test]
    fn keeps_to_its_limits() {
        let mut a = Mac::new("a", 0);
        for i in 0..MOST as u64 {
            a.send(&format!("p{i}"), "b", i);
        }
        // Full: it says so, and nothing that may not have come yet makes room.
        let more = |a: &mut Mac, t: u64| a.state.mail.send("https://more.example.com/", "more", "b", t);
        assert_eq!(more(&mut a, MOST as u64), Err(FULL));
        assert!(FULL.contains(&MOST.to_string()));
        let out = a.state.mail.outgoing(MOST as u64);
        assert_eq!((out.len(), out[0].title.as_str()), (MOST, "p0"));
        a.sync(&mut Vec::new(), 1000, true);
        assert_eq!(more(&mut a, 1000 + WEEK - 1), Err(FULL));
        assert_eq!(more(&mut a, 1000 + WEEK), Ok(()), "a week in the repo makes room");
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "valerie://page/history", "about:blank", "https://", "data:text/html,x", ""] {
            assert!(a.state.mail.send(bad, "", "b", 1).is_err(), "{bad}");
        }
        // Ids that are still in a file are never forgotten, whatever else came since.
        let mut m = Mail::default();
        let from = |ids: std::ops::Range<usize>| DeviceTabs {
            id: "a".into(),
            sent: ids.map(|i| SentTab { id: i.to_string(), to: "b".into(), url: "https://x.example".into(), ..Default::default() }).collect(),
            ..Default::default()
        };
        let old = from(0..MOST);
        assert_eq!(m.take(&[old.clone()], "b").len(), MOST);
        for n in 1..40 {
            assert_eq!(m.take(&[old.clone(), DeviceTabs { id: "c".into(), ..from(n * MOST..(n + 1) * MOST) }], "b").len(), MOST);
        }
        assert!(m.got.len() <= REMEMBERED);
        assert!(m.take(&[old], "b").is_empty());
    }

    #[test]
    fn what_cant_be_read_costs_nothing_else() {
        let s: State = serde_json::from_str(r#"{ "spaces": [{ "name": "Personal" }], "mail": { "out": 7 } }"#).unwrap();
        assert_eq!((s.spaces.len(), s.mail), (1, Mail::default()));
        let d: DeviceTabs = serde_json::from_str(r#"{ "device": "iPhone", "updated": 1, "spaces": [], "sent": "later", "takes_tabs": [] }"#).unwrap();
        assert!(d.sent.is_empty() && !d.takes_tabs);
        // Each part and each entry by itself.
        let m = |words: &str| serde_json::from_str::<Mail>(words).unwrap();
        assert_eq!(m(r#"{ "out": 7, "got": ["a", 1, null, "b"], "unseen": {} }"#).got, ["a", "b"]);
        let m = m(r#"{ "out": [1, {}, { "tab": { "id": "x", "to": "b", "url": "https://x.example/" }, "up": 5 }], "got": "all", "unseen": [4, "five"] }"#);
        assert_eq!((m.out.len(), m.out[0].tab.id.as_str(), m.out[0].up, m.got.len(), m.unseen), (1, "x", Some(5), 0, vec![4]));
    }

    #[test]
    fn an_older_version_in_between_opens_nothing_again() {
        let dir = std::env::temp_dir().join(format!("valerie-mail-{}", crate::crypt::hex(&crate::crypt::random::<6>())));
        let file = dir.join("state.json");
        let (mut a, mut b) = (Mac::new("a", 0), Mac::new("b", 0));
        let mut repo = Vec::new();
        a.send("one", "b", 100);
        a.sync(&mut repo, 100, true);
        assert_eq!(b.sync(&mut repo, 101, true), 1);
        b.send("back", "a", 102);
        b.state.save(&file).unwrap();
        let known = b.state.mail.clone();
        // The older version saves what it knows.
        let mut old = serde_json::to_value(&b.state).unwrap();
        old.as_object_mut().unwrap().remove("mail");
        std::fs::write(&file, old.to_string()).unwrap();
        b.state = State::load(&file);
        assert_eq!(b.state.mail, known);
        assert_eq!(b.sync(&mut repo, 103, true), 0);
        assert_eq!(b.pages(), ["one"]);
        // A state that has the field wins, whatever the copy says, and one that can't be read starts without either.
        std::fs::write(&file, r#"{ "mail": { "got": ["z"] } }"#).unwrap();
        assert_eq!(State::load(&file).mail.got, ["z"]);
        std::fs::write(&file, "{").unwrap();
        assert_eq!(State::load(&file).mail, Mail::default());
        // No copy, or a broken one: as if nothing had come.
        std::fs::write(&file, "{}").unwrap();
        std::fs::write(dir.join("sent-tabs.json"), "?").unwrap();
        assert_eq!(State::load(&file).mail, Mail::default());
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn what_came_isnt_archived_before_you_saw_it() {
        let (mut a, mut b) = (Mac::new("a", 0), Mac::new("b", 0));
        b.state.spaces.push(Space { name: "Work".into(), ..Default::default() });
        let mut repo = Vec::new();
        a.send("one", "b", 100);
        a.sync(&mut repo, 100, true);
        assert_eq!(b.sync(&mut repo, 101, true), 1);
        let (came, now) = (b.state.spaces[0].today[0], crate::state::now());
        let other = b.state.add_tab(0, "https://other.example/", true);
        b.restart();
        assert_eq!(b.state.old_tabs(DAY, now + 9 * DAY), [other]);
        // You're in another space, so it's still news.
        b.state.active_space = 1;
        assert!(!b.state.see_arrived(now + 9 * DAY));
        assert_eq!(b.state.old_tabs(DAY, now + 9 * DAY), [other]);
        b.state.active_space = 0;
        assert!(b.state.see_arrived(now + 9 * DAY));
        assert_eq!(b.state.old_tabs(DAY, now + 9 * DAY), [other], "its day starts now");
        assert_eq!(b.state.old_tabs(DAY, now + 11 * DAY).len(), 2);
        assert!(!b.state.see_arrived(now + 11 * DAY) && b.state.tabs[&came].last_active == now + 9 * DAY);
    }

    #[test]
    fn devices_with_the_same_name_are_told_apart() {
        let now = crate::state::now();
        let d = |id: &str, name: &str, ago: u64| DeviceTabs { id: id.into(), device: name.into(), updated: now - ago, takes_tabs: true, ..Default::default() };
        let all = [d("old", "iPhone", 40 * DAY + 60), d("m", "Mac", 5), d("new", "iphone ", 180), d("me", "Mac", 0), d("n", "", 9 * DAY)];
        let p = places(&all, "me");
        assert_eq!(p.iter().map(|p| p.id.as_str()).collect::<Vec<_>>(), ["m", "new", "n", "old"]);
        assert_eq!(p.iter().map(|p| p.label.as_str()).collect::<Vec<_>>(), ["Mac", "iphone (last heard from 3m ago)", "another device", "iPhone (last heard from 40d ago)"]);
    }

    #[test]
    fn opens_where_the_routes_say() {
        let mut s: State = serde_json::from_str(r#"{ "spaces": [{ "name": "Personal" }, { "name": "Work" }] }"#).unwrap();
        let sent = vec![
            SentTab { id: "1".into(), to: "b".into(), url: "https://github.com/x".into(), title: "Code".into(), at: 1 },
            SentTab { id: "2".into(), to: "b".into(), url: "https://news.example".into(), title: "".into(), at: 1 },
        ];
        let d = DeviceTabs { id: "a".into(), device: "iPhone".into(), sent, ..Default::default() };
        let came = s.receive_tabs(&[d], "b", &[Route { pattern: "github.com".into(), space: "Work".into() }], true);
        assert_eq!((s.spaces[0].today.len(), s.spaces[1].today.len(), s.active_tab()), (1, 1, None));
        // What's logged and shown in a page names neither title nor address; the system's notification may have the title.
        assert_eq!(news(&came).unwrap(), "2 tabs from iPhone");
        assert_eq!(came.iter().map(|c| news(std::slice::from_ref(c)).unwrap()).collect::<Vec<_>>(), ["Tab from iPhone"; 2]);
        assert_eq!([&came[..1], &came[1..], &came[..]].map(|c| details(&s, c)), ["Code", "Click to open it", "Click to open it"]);
        assert!(news(&[]).is_none());
        // And a page without a title goes without one.
        assert_eq!([0, 1].map(|i| title(&s.tabs[&came[i].1])), ["Code", ""]);
        let named = Tab { url: "https://x.example/".into(), title: "https://x.example/".into(), ..Default::default() };
        assert_eq!((title(&named), title(&Tab { custom_title: Some("Mine".into()), ..named.clone() })), ("", "Mine"));
    }
}
