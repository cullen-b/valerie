//! Moving everything over from another browser: the common form each browser's reader makes (`Found`), putting that into
//! Valerie (`apply`), checking that nothing went missing (`verify`), and taking it back (`undo`). moving_arc.rs reads Arc,
//! moving_chromium.rs reads what every Chromium browser keeps, and moving_ui.rs shows it. See
//! docs/superpowers/specs/2026-12-24-browser-import-design.md.
use crate::config::{SpaceConfig, Theme, ThemeRef};
use crate::import::Visited;
use crate::command::TabId;
use crate::state::{HistoryEntry, Node, Space, State, Tab};
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::path::PathBuf;

/// One thing in a sidebar, named by the other browser's own id.
#[derive(Debug, Clone, PartialEq)]
pub enum Item {
    /// `name` is what the person called it, when they did.
    Tab { id: String, url: String, title: String, name: Option<String> },
    Folder { id: String, name: String, children: Vec<Item> },
    Split { id: String, children: Vec<Item> },
}

#[derive(Debug, Clone, Default)]
pub struct FoundSpace {
    pub id: String,
    /// Empty when it has none.
    pub name: String,
    pub profile: String,
    pub icon: Option<String>,
    pub theme: Option<Theme>,
    pub pinned: Vec<Item>,
    pub open: Vec<Item>,
}

/// Something that couldn't come over, and why. Never holds a password, a cookie or a username.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Left {
    /// tab | login | locked | extension | boost | other
    pub kind: String,
    pub what: String,
    pub why: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub link: Option<String>,
}

impl Left {
    pub fn new(kind: &str, what: impl Into<String>, why: impl Into<String>) -> Self {
        Self { kind: kind.into(), what: what.into(), why: why.into(), link: None }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Count {
    pub tabs: usize,
    pub folders: usize,
    pub splits: usize,
    pub spaces: usize,
}

/// Everything read from another browser, but for its secrets.
#[derive(Debug, Clone, Default)]
pub struct Found {
    pub browser: String,
    /// Its profiles: the browser's own key, and the name to use.
    pub profiles: Vec<(String, String)>,
    pub spaces: Vec<FoundSpace>,
    pub favorites: Vec<(String, Vec<Item>)>,
    pub bookmarks: Vec<(String, Vec<Item>)>,
    /// The pages of each profile.
    pub history: Vec<(String, Vec<Visited>)>,
    /// A container → the profile that it's in. Without a space of its own it only comes along with that one.
    pub within: BTreeMap<String, String>,
    pub left: Vec<Left>,
    /// Worth knowing, but nothing is missing.
    pub notes: Vec<String>,
    /// Its sidebar counted another way than it was read.
    pub raw: Count,
}

pub fn count(items: &[Item]) -> Count {
    let mut c = Count::default();
    for i in items {
        match i {
            Item::Tab { .. } => c.tabs += 1,
            Item::Folder { children, .. } | Item::Split { children, .. } => {
                let inner = count(children);
                c.tabs += inner.tabs;
                c.folders += inner.folders + usize::from(matches!(i, Item::Folder { .. }));
                c.splits += inner.splits + usize::from(matches!(i, Item::Split { .. }));
            }
        }
    }
    c
}

fn sum(lists: impl IntoIterator<Item = Count>) -> Count {
    lists.into_iter().fold(Count::default(), |a, b| Count { tabs: a.tabs + b.tabs, folders: a.folders + b.folders, splits: a.splits + b.splits, spaces: a.spaces + b.spaces })
}

impl Found {
    /// What was read of the sidebar (not the bookmarks).
    pub fn sidebar(&self) -> Count {
        let mut c = sum(self.spaces.iter().flat_map(|s| [count(&s.pinned), count(&s.open)]).chain(self.favorites.iter().map(|(_, f)| count(f))));
        c.spaces = self.spaces.len();
        c
    }

    /// The pages of these profiles, newest first, each address once.
    pub fn pages(&self, of: impl Fn(&str) -> bool) -> Vec<Visited> {
        let mut all: HashMap<&str, Visited> = HashMap::new();
        for v in self.history.iter().filter(|h| of(&h.0)).flat_map(|h| &h.1) {
            let e = all.entry(&v.url).or_insert_with(|| v.clone());
            if v.last > e.last {
                (e.last, e.title) = (v.last, v.title.clone());
            }
            e.visits = e.visits.max(v.visits);
        }
        let mut out: Vec<Visited> = all.into_values().collect();
        out.sort_by(|a, b| b.last.cmp(&a.last).then_with(|| a.url.cmp(&b.url)));
        out
    }

    /// What the file has and reading didn't find, going by a count that was made another way. The rest still comes over.
    pub fn unread(&self) -> Vec<Left> {
        let mut got = self.sidebar();
        got.tabs += self.left.iter().filter(|l| l.kind == "tab").count();
        if got != self.raw {
            crate::log::line("import", format!("{}: read {got:?}, but its file has {:?}", self.browser, self.raw));
        }
        let why = |with: &str| format!("{} has {with} in its files, but Valerie couldn't tell where", title(&self.browser));
        let more = |raw: usize, got: usize, one: &str, many: &str| (raw > got).then(|| Left::new("other", if raw - got == 1 { format!("1 {one}") } else { format!("{} {many}", raw - got) }, why(if raw - got == 1 { "it" } else { "them" })));
        [more(self.raw.tabs, got.tabs, "tab", "tabs"), more(self.raw.folders, got.folders, "folder", "folders"), more(self.raw.splits, got.splits, "split", "splits"), more(self.raw.spaces, got.spaces, "space", "spaces")].into_iter().flatten().collect()
    }
}

/// What to bring, from "Choose What Comes Over". The default is everything.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct Choices {
    /// Ids of the spaces to leave out.
    pub skip_spaces: BTreeSet<String>,
    pub favorites: bool,
    pub open_tabs: bool,
    pub bookmarks: bool,
    pub history: bool,
    pub passwords: bool,
    pub sign_ins: bool,
    /// The other browser's profile → the profile of Valerie's that the person wants it in.
    pub join: BTreeMap<String, String>,
}

impl Default for Choices {
    fn default() -> Self {
        Self { skip_spaces: BTreeSet::new(), favorites: true, open_tabs: true, bookmarks: true, history: true, passwords: true, sign_ins: true, join: BTreeMap::new() }
    }
}

/// What `apply` has to know about Valerie's settings.
#[derive(Debug, Clone, Default)]
pub struct Here {
    pub profiles: Vec<String>,
    pub spaces: Vec<SpaceConfig>,
    /// The person has a `spaces` list of their own (not the built-in one).
    pub own_spaces: bool,
    /// Other devices share these settings, so none of the spaces in them make way.
    pub shared: bool,
    pub favorites_row: bool,
    /// Profiles with logins or site data in them.
    pub used_profiles: BTreeSet<String>,
    pub split_max: usize,
    /// What came from other browsers: nothing of this one goes into their spaces and profiles.
    pub others: Vec<Record>,
}

/// New spaces and profiles, kept beside the settings until the person keeps the import (the settings file syncs).
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Overlay {
    /// The built-in spaces were all empty, so the browser's own take their place.
    pub replace: bool,
    pub profiles: Vec<String>,
    pub spaces: Vec<SpaceConfig>,
    /// The names of all spaces in the person's order, once they've moved one.
    pub order: Vec<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Login {
    pub vault: String,
    pub origin: String,
    pub username: String,
    /// When the other browser last changed it (unix seconds).
    pub modified: u64,
}

/// What an import added, so it can be taken back.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Added {
    /// Each tab with the address it came with.
    pub tabs: BTreeMap<TabId, String>,
    pub folders: BTreeSet<TabId>,
    pub ids: Vec<String>,
    pub spaces: Vec<String>,
    pub profiles: Vec<String>,
    /// Empty built-in spaces that made way, to put back.
    pub made_way: Vec<Space>,
    /// Pages, each with the last visit it came with.
    pub history: BTreeMap<String, u64>,
    /// Pages known already, as they were: visits, last visit, and the last visit the import gave them.
    pub history_changed: BTreeMap<String, (u32, u64, u64)>,
    pub logins: Vec<Login>,
    /// Sites signed in to: (profile, domain).
    pub sites: BTreeSet<(String, String)>,
    /// Profiles whose sign-ins went along to Chromium.
    pub chromium: BTreeSet<String>,
}

/// What Undo and Keep still have to do outside Valerie's own files. Written down, so quitting halfway doesn't lose it.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Unfinished {
    pub take_back: Vec<Login>,
    pub release: Vec<Login>,
    pub sites: BTreeMap<String, BTreeSet<String>>,
    /// The same sites in Chromium, which can only forget them while it shows a page of the profile.
    pub chromium: BTreeMap<String, BTreeSet<String>>,
}

/// One browser's import, kept in the data folder (imports/<browser>.json).
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Record {
    pub browser: String,
    pub at: u64,
    /// Not kept yet: undo is offered, and nothing new has gone to other devices.
    pub held: bool,
    /// The person wants it kept: that happens once the other devices' changes are in, so theirs aren't written over.
    pub keep: bool,
    /// Set while Undo writes its files. When Valerie stops in between, it starts over.
    pub undoing: bool,
    /// The other browser's ids brought at any time, and what they became.
    pub seen: BTreeMap<String, TabId>,
    pub profiles: BTreeMap<String, String>,
    pub spaces: BTreeMap<String, String>,
    /// What the person chose the last time, and which of the browser's profiles came along then.
    pub choices: Choices,
    pub brought: BTreeSet<String>,
    pub overlay: Overlay,
    /// The next id the state would give out after this import: a state file from before it doesn't have these tabs.
    pub upto: TabId,
    pub unfinished: Unfinished,
    /// Profiles whose sign-ins still have to go along when Chromium first shows a page in them.
    pub to_chromium: BTreeSet<String>,
    /// How many passwords came from a file that the person exported.
    pub file_passwords: usize,
    pub added: Added,
    pub receipt: Receipt,
}

/// What the person sees afterwards.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Receipt {
    pub found: Count,
    /// Of the sidebar: what is in Valerie now that came from there.
    pub here: Count,
    /// Left out because the person chose to, or because they removed it from Valerie since.
    pub skipped: usize,
    pub bookmarks: usize,
    pub history: usize,
    pub history_total: usize,
    pub passwords: usize,
    pub sites: usize,
    /// working | done | locked | refused | failed | stopped | off
    pub secrets: String,
    pub left: Vec<Left>,
    /// Worth knowing, but nothing is missing.
    pub notes: Vec<String>,
    /// Each space and the profile it signs in with.
    pub places: Vec<(String, String)>,
    /// The person chose to leave something out.
    pub partly: bool,
    pub undone: bool,
}

impl Receipt {
    /// Whether everything that was found is here, and nothing was left over.
    pub fn everything(&self) -> bool {
        self.secrets == "done" && self.skipped == 0 && !self.partly && self.history >= self.history_total && self.left.is_empty() && self.found == self.here
    }
}

// ---------------------------------------------------------------- names

pub fn unique(want: &str, browser: &str, taken: impl Fn(&str) -> bool) -> String {
    let base = if taken(want) { format!("{want} ({})", title(browser)) } else { want.to_string() };
    let mut name = base.clone();
    let mut n = 2;
    while taken(&name) {
        name = format!("{base} {n}");
        n += 1;
    }
    name
}

/// Tests of the whole app point this at made-up files (`VALERIE_ARC_FOLDER` and so on). It does nothing outside a test copy.
pub fn test_folder(browser: &str) -> Option<PathBuf> {
    (cfg!(test) || crate::update::is_test_instance()).then(|| std::env::var_os(format!("VALERIE_{}_FOLDER", browser.to_uppercase())).map(PathBuf::from)).flatten()
}

/// "arc" → "Arc".
pub fn title(browser: &str) -> String {
    browser[..1].to_uppercase() + &browser[1..]
}

fn urls(items: &[Item], out: &mut Vec<String>) {
    for i in items {
        match i {
            Item::Tab { url, .. } => out.push(url.clone()),
            Item::Folder { children, .. } | Item::Split { children, .. } => urls(children, out),
        }
    }
}

// ---------------------------------------------------------------- putting it in

struct Put<'a> {
    state: &'a mut State,
    rec: &'a mut Record,
    /// Tabs already in the space that the older importer brought: address → tabs not matched yet.
    known: HashMap<String, Vec<TabId>>,
    known_folders: Vec<(String, TabId)>,
    space: usize,
    open: bool,
    now: u64,
}

impl Put<'_> {
    fn tab(&mut self, id: &str, url: &str, title: &str, name: &Option<String>) -> Option<TabId> {
        if self.rec.seen.contains_key(id) {
            return None;
        }
        self.rec.added.ids.push(id.to_string());
        if let Some(have) = self.known.get_mut(url).filter(|v| !v.is_empty()) {
            let tab = have.remove(0);
            self.rec.seen.insert(id.into(), tab);
            return None;
        }
        let new = self.state.new_id();
        let t = Tab {
            id: new,
            url: url.into(),
            title: title.into(),
            custom_title: name.clone(),
            pinned_url: (!self.open).then(|| url.to_string()),
            last_active: self.now,
            imported: self.open,
            ..Default::default()
        };
        self.state.tabs.insert(new, t);
        self.state.held_tabs.insert(new);
        self.rec.seen.insert(id.into(), new);
        self.rec.added.tabs.insert(new, url.into());
        Some(new)
    }

    /// The new nodes for these items. What belongs in a folder that's here already goes straight into it.
    fn nodes(&mut self, items: &[Item]) -> Vec<Node> {
        let mut out = Vec::new();
        for i in items {
            match i {
                Item::Tab { id, url, title, name } => out.extend(self.tab(id, url, title, name).map(|id| Node::Tab { id })),
                Item::Folder { id, name, children } => {
                    let here = match self.rec.seen.get(id).copied() {
                        Some(f) if folder_in(&mut self.state.spaces[self.space], f).is_some() => Some((f, true)),
                        // Sync makes a folder again, with another id, when it changed on another device.
                        Some(f) => {
                            let mut all = Vec::new();
                            folders(&self.state.spaces[self.space].pinned, &mut all);
                            let used: BTreeSet<TabId> = self.rec.seen.values().copied().collect();
                            Some(all.iter().find(|(n, x)| n == name && !used.contains(x)).map_or((f, false), |(_, x)| (*x, true)))
                        }
                        None => self.known_folders.iter().position(|(n, _)| n == name).map(|p| (self.known_folders.remove(p).1, true)),
                    };
                    let inside = self.nodes(children);
                    match here {
                        Some((f, true)) => {
                            if self.rec.seen.insert(id.clone(), f).is_none() {
                                self.rec.added.ids.push(id.clone());
                            }
                            if let Some(c) = folder_in(&mut self.state.spaces[self.space], f) {
                                c.extend(inside);
                            }
                        }
                        // Removed here since: it only comes back for something new in it.
                        Some((_, false)) if inside.is_empty() => {}
                        // All that's in it is somewhere else in Valerie already, so it would be empty.
                        None if inside.is_empty() && !children.is_empty() => {}
                        _ => {
                            let new = self.state.new_id();
                            if self.rec.seen.insert(id.clone(), new).is_none() {
                                self.rec.added.ids.push(id.clone());
                            }
                            self.rec.added.folders.insert(new);
                            self.state.held_tabs.insert(new);
                            out.push(Node::Folder { id: new, name: name.clone(), open: false, children: inside });
                        }
                    }
                }
                Item::Split { id, children } => {
                    let new = self.nodes(children);
                    let first = !self.rec.seen.contains_key(id);
                    if first {
                        self.rec.seen.insert(id.clone(), 0);
                        self.rec.added.ids.push(id.clone());
                        let group: Vec<TabId> = children.iter().filter_map(|c| if let Item::Tab { id, .. } = c { self.rec.seen.get(id).copied() } else { None }).collect();
                        let sp = &mut self.state.spaces[self.space];
                        if group.len() > 1 && !sp.splits.iter().any(|g| g.iter().any(|t| group.contains(t))) {
                            sp.splits.push(group);
                        }
                    }
                    out.extend(new);
                }
            }
        }
        out
    }
}

fn folder_in(space: &mut Space, folder: TabId) -> Option<&mut Vec<Node>> {
    fn find(nodes: &mut [Node], folder: TabId) -> Option<&mut Vec<Node>> {
        for n in nodes {
            if let Node::Folder { id, children, .. } = n {
                if *id == folder {
                    return Some(children);
                }
                if let Some(c) = find(children, folder) {
                    return Some(c);
                }
            }
        }
        None
    }
    let Space { pinned, kept, .. } = space;
    find(pinned, folder).or_else(|| find(kept, folder))
}

fn folders(nodes: &[Node], out: &mut Vec<(String, TabId)>) {
    for n in nodes {
        if let Node::Folder { id, name, children, .. } = n {
            out.push((name.clone(), *id));
            folders(children, out);
        }
    }
}

struct Plan {
    id: String,
    name: String,
    profile: String,
    icon: Option<String>,
    theme: Option<Theme>,
    pinned: Vec<Item>,
    open: Vec<Item>,
}

/// Puts everything into Valerie. When the check afterwards finds anything missing, the state is as it was before.
pub fn apply(state: &mut State, here: &Here, found: &Found, choices: &Choices, before: Option<Record>, now: u64) -> Result<Record> {
    let unread = found.unread();
    if found.raw.tabs > 0 && found.sidebar().tabs == 0 && !unread.is_empty() {
        bail!("Valerie couldn't read any of its tabs");
    }
    let saved = state.clone();
    let result = put(state, here, found, choices, before, now).map(|mut rec| {
        rec.receipt.left.extend(unread);
        rec
    });
    if result.is_err() {
        *state = saved;
    }
    result
}

fn put(state: &mut State, here: &Here, found: &Found, choices: &Choices, before: Option<Record>, now: u64) -> Result<Record> {
    let browser = found.browser.clone();
    let mut rec = before.unwrap_or_default();
    let fresh = rec.seen.is_empty();
    let earlier: BTreeSet<String> = rec.seen.keys().cloned().collect();
    // An import that's still held grows; one that was kept can't be undone any more, so this starts a new one.
    if !rec.held {
        rec.added = Added::default();
        rec.overlay = Overlay::default();
    }
    (rec.browser, rec.at, rec.held, rec.keep) = (browser.clone(), now, true, false);
    // What the last Undo couldn't take away belongs to this import now, so its Undo tries again.
    let undone = std::mem::take(&mut rec.unfinished);
    rec.unfinished.release = undone.release;
    rec.added.logins.extend(undone.take_back);
    rec.added.chromium.extend(undone.chromium.keys().cloned());
    for (p, sites) in undone.sites.into_iter().chain(undone.chromium) {
        rec.added.sites.extend(sites.into_iter().map(|s| (p.clone(), s)));
    }
    let brought = |s: &&FoundSpace| !choices.skip_spaces.contains(&s.id);
    // Without any of its spaces, nothing else of a profile comes over either.
    let out = |key: &str| found.spaces.iter().any(|s| s.profile == key) && !found.spaces.iter().filter(brought).any(|s| s.profile == key);
    let skipped = |key: &str| out(key) || !found.spaces.iter().any(|s| s.profile == key) && found.within.get(key).is_some_and(|p| out(p));
    rec.choices = choices.clone();
    rec.brought = found.profiles.iter().map(|p| p.0.clone()).filter(|k| !skipped(k)).collect();
    // A space with something from another browser is never this one's.
    let claimed = |name: &str| here.others.iter().any(|r| r.spaces.values().any(|n| n.eq_ignore_ascii_case(name)));

    // Nothing of the person's own is in the built-in spaces, so the browser's take their place.
    let empty = |state: &State, i: usize| state.order(i, false).is_empty();
    let built_in = |state: &State, i: usize| here.spaces.iter().any(|s| s.name == state.spaces[i].name);
    let replace = fresh && !here.own_spaces && !here.shared && found.spaces.iter().any(|s| brought(&s)) && (0..state.spaces.len()).all(|i| empty(state, i) && built_in(state, i)) && state.favorites.is_empty();
    if replace {
        rec.overlay.replace = true;
        rec.added.made_way = std::mem::take(&mut state.spaces);
        state.active_space = 0;
    }

    // Spaces that the importer before this one made: most of the space's tabs are there already.
    let mut adopted: BTreeMap<String, usize> = BTreeMap::new();
    for s in found.spaces.iter().filter(brought).filter(|s| !rec.spaces.contains_key(&s.id) && !s.name.is_empty()) {
        let Some(i) = state.space_index(&s.name).filter(|_| !claimed(&s.name)) else { continue };
        let mine: BTreeSet<String> = state.order(i, false).iter().filter_map(|t| state.tabs.get(t)).flat_map(|t| [Some(t.url.clone()), t.pinned_url.clone()]).flatten().collect();
        let mut theirs = Vec::new();
        urls(&s.pinned, &mut theirs);
        urls(&s.open, &mut theirs);
        if theirs.len() > 1 && theirs.iter().filter(|u| mine.contains(*u)).count() * 2 >= theirs.len() {
            adopted.insert(s.id.clone(), i);
        }
    }

    // Profiles: the one from last time, the one the person chose, that of a space being filled in, an unused one with the
    // same name, or a new one.
    let profile_of = |name: &str| -> Option<String> { here.spaces.iter().find(|s| s.name == name).and_then(|s| s.profile.clone()).or_else(|| here.profiles.first().cloned()) };
    let mut profiles: Vec<String> = here.profiles.clone();
    // Never two of the browser's profiles in one of Valerie's: that would mix two accounts.
    let mut given: BTreeSet<String> = rec.profiles.values().filter(|p| profiles.contains(p)).cloned().collect();
    for (key, name) in found.profiles.iter().filter(|p| !skipped(&p.0)) {
        if rec.profiles.get(key).is_some_and(|p| profiles.contains(p)) {
            continue;
        }
        let free = |p: &String| !given.contains(p);
        let chosen = choices.join.get(key).filter(|p| profiles.contains(p)).cloned().filter(free);
        let filled = found.spaces.iter().filter(|s| s.profile == *key).find_map(|s| adopted.get(&s.id)).and_then(|i| profile_of(&state.spaces[*i].name)).filter(free);
        // One that another import made is its own, even when nothing is in it yet.
        let used = |p: &String| here.used_profiles.contains(p) || here.others.iter().any(|r| r.profiles.values().any(|x| x == p));
        let same = profiles.iter().find(|p| p.eq_ignore_ascii_case(name) && !used(p) && free(p)).cloned();
        let to = chosen.or(filled).or(same).unwrap_or_else(|| {
            let new = unique(name, &browser, |n| profiles.iter().any(|p| p.eq_ignore_ascii_case(n)));
            profiles.push(new.clone());
            rec.added.profiles.push(new.clone());
            rec.overlay.profiles.push(new.clone());
            new
        });
        given.insert(to.clone());
        rec.profiles.insert(key.clone(), to);
    }
    let in_valerie = |rec: &Record, key: &str| rec.profiles.get(key).cloned().or_else(|| here.profiles.first().cloned()).unwrap_or_else(|| "Personal".into());

    // The spaces to fill, with each profile's favorites and bookmarks in its first one.
    let mut grouped = false;
    let mut plans: Vec<Plan> = found
        .spaces
        .iter()
        .filter(brought)
        .map(|s| {
            // Valerie keeps folders in the pinned part, so a group of open tabs goes there.
            let (groups, open): (Vec<Item>, Vec<Item>) = s.open.iter().filter(|_| choices.open_tabs).cloned().partition(is_folder);
            grouped |= !groups.is_empty();
            Plan { id: s.id.clone(), name: s.name.trim().to_string(), profile: s.profile.clone(), icon: s.icon.clone(), theme: s.theme.clone(), pinned: [s.pinned.clone(), groups].concat(), open }
        })
        .collect();
    let mut first = |key: &str| -> usize {
        plans.iter().position(|p| p.profile == key).unwrap_or_else(|| {
            plans.push(Plan { id: format!("profile:{key}"), name: String::new(), profile: key.into(), icon: None, theme: None, pinned: Vec::new(), open: Vec::new() });
            plans.len() - 1
        })
    };
    let mut row: Vec<Item> = Vec::new();
    let mut extra: Vec<(usize, Vec<Item>, bool)> = Vec::new();
    let main = found.profiles.first().map(|p| p.0.clone()).unwrap_or_default();
    for (key, items) in found.favorites.iter().filter(|(k, i)| choices.favorites && !i.is_empty() && !skipped(k)) {
        // The row of favorites has no folders.
        let (in_row, rest): (Vec<Item>, Vec<Item>) = items.iter().cloned().partition(|i| here.favorites_row && *key == main && !is_folder(i));
        row.extend(in_row);
        if !rest.is_empty() {
            extra.push((first(key), rest, true));
        }
    }
    for (key, items) in found.bookmarks.iter().filter(|(k, i)| choices.bookmarks && !i.is_empty() && !skipped(k)) {
        let folder = Item::Folder { id: format!("bookmarks:{key}"), name: format!("{} Bookmarks", title(&browser)), children: items.clone() };
        extra.push((first(key), vec![folder], false));
    }
    for (i, items, front) in extra {
        if front {
            plans[i].pinned.splice(0..0, items);
        } else {
            plans[i].pinned.extend(items);
        }
    }

    // Where one of its spaces went. When that one is gone, another browser's can have the name.
    let went = |state: &State, rec: &Record, p: &Plan| -> Option<usize> {
        let n = rec.spaces.get(&p.id)?;
        state.space_index(n).filter(|_| !claimed(n) || profile_of(n).as_ref() == Some(&in_valerie(rec, &p.profile)))
    };
    // A space that the person removed only comes back for something new in it.
    plans.retain(|p| {
        let mut ids = Vec::new();
        p.pinned.iter().chain(&p.open).for_each(|x| ids_of(x, &mut ids));
        !rec.spaces.contains_key(&p.id) || went(state, &rec, p).is_some() || ids.iter().any(|(id, _)| !earlier.contains(id))
    });

    let mut made_now = BTreeSet::new();
    for p in &plans {
        let profile = in_valerie(&rec, &p.profile);
        let want = if p.name.is_empty() { found.profiles.iter().find(|x| x.0 == p.profile).map_or_else(|| title(&browser), |x| x.1.clone()) } else { p.name.clone() };
        let at = went(state, &rec, p)
            .or_else(|| adopted.get(&p.id).copied())
            .or_else(|| state.space_index(&want).filter(|i| empty(state, *i) && !claimed(&want) && profile_of(&state.spaces[*i].name).as_ref() == Some(&profile) && !rec.spaces.values().any(|n| n.eq_ignore_ascii_case(&want))));
        let i = at.unwrap_or_else(|| {
            let taken = |n: &str| state.space_index(n).is_some();
            // Two of the browser's own with one name are "Work" and "Work 2".
            let name = if taken(&want) && rec.added.spaces.iter().any(|n| n.eq_ignore_ascii_case(&want)) {
                (2..).map(|n| format!("{want} {n}")).find(|n| !taken(n)).unwrap_or_default()
            } else {
                unique(&want, &browser, taken)
            };
            rec.added.spaces.retain(|n| *n != name);
            rec.overlay.spaces.retain(|s| s.name != name);
            rec.added.spaces.push(name.clone());
            made_now.insert(name.clone());
            rec.overlay.spaces.push(SpaceConfig { name: name.clone(), profile: Some(profile.clone()), theme: p.theme.clone().map(ThemeRef::Inline), icon: p.icon.clone(), folder: None, settings: None });
            state.held_spaces.insert(name.clone());
            state.spaces.push(Space { name, profile: Some(profile.clone()), ..Default::default() });
            state.spaces.len() - 1
        });
        rec.spaces.insert(p.id.clone(), state.spaces[i].name.clone());

        let mut known: HashMap<String, Vec<TabId>> = HashMap::new();
        let mut known_folders = Vec::new();
        if adopted.contains_key(&p.id) {
            for id in state.order(i, false) {
                if let Some(t) = state.tabs.get(&id) {
                    known.entry(t.pinned_url.clone().unwrap_or_else(|| t.url.clone())).or_default().push(id);
                }
            }
            folders(&state.spaces[i].pinned, &mut known_folders);
        }
        let mut put = Put { state, rec: &mut rec, known, known_folders, space: i, open: false, now };
        let pinned = put.nodes(&p.pinned);
        put.state.spaces[i].pinned.extend(pinned);
        put.open = true;
        let open = put.nodes(&p.open);
        let mut ids = Vec::new();
        flat(&open, &mut ids);
        put.state.spaces[i].today.extend(ids);
    }
    if !row.is_empty() {
        let mut put = Put { state, rec: &mut rec, known: HashMap::new(), known_folders: Vec::new(), space: 0, open: false, now };
        let mut ids = Vec::new();
        flat(&put.nodes(&row), &mut ids);
        put.state.favorites.extend(ids);
    }
    state.tidy_splits();

    // The receipt counts what is really there, not what was meant to be.
    let mut r = Receipt { found: found.sidebar(), secrets: "working".into(), left: found.left.clone(), notes: found.notes.clone(), ..Default::default() };
    verify(state, &plans, &row, &rec, &made_now, &earlier)?;
    let live = |id: &str| rec.seen.get(id).is_some_and(|t| state.tabs.contains_key(t));
    for s in &found.spaces {
        r.here.spaces += usize::from(rec.spaces.get(&s.id).is_some_and(|n| state.space_index(n).is_some()));
    }
    let sidebar = found.spaces.iter().flat_map(|s| s.pinned.iter().chain(&s.open)).chain(found.favorites.iter().flat_map(|f| &f.1));
    let mut ids = Vec::new();
    sidebar.for_each(|i| ids_of(i, &mut ids));
    r.here.tabs = ids.iter().filter(|(id, kind)| *kind == 't' && live(id)).count();
    // One without a number wasn't made, because its tabs were here already.
    let mut planned = Vec::new();
    plans.iter().flat_map(|p| p.pinned.iter().chain(&p.open)).for_each(|i| ids_of(i, &mut planned));
    let planned: BTreeSet<String> = planned.into_iter().map(|x| x.0).collect();
    r.here.folders = ids.iter().filter(|(id, kind)| *kind == 'f' && rec.seen.get(id).map_or(planned.contains(id), |f| state.spaces.iter().any(|s| has_folder(&s.pinned, *f) || has_folder(&s.kept, *f)))).count();
    r.here.splits = ids.iter().filter(|(id, kind)| *kind == 's' && rec.seen.contains_key(id)).count();
    r.skipped = r.found.tabs - r.here.tabs;
    if choices.bookmarks {
        let mut ids = Vec::new();
        found.bookmarks.iter().flat_map(|b| &b.1).for_each(|i| ids_of(i, &mut ids));
        r.bookmarks = ids.iter().filter(|(id, kind)| *kind == 't' && live(id)).count();
    }
    let pages = found.pages(|k| !skipped(k));
    r.history_total = pages.len();
    if choices.history {
        r.history = history(state, &pages, &mut rec.added, &here.others);
    }
    for p in &plans {
        r.places.push((rec.spaces[&p.id].clone(), in_valerie(&rec, &p.profile)));
    }
    if found.favorites.iter().any(|(k, i)| choices.favorites && !i.is_empty() && !(here.favorites_row && *k == main)) {
        r.notes.push("Favorites are at the top of the pinned tabs in the first space of their profile.".into());
    }
    if grouped {
        r.notes.push("Groups of open tabs are folders at the end of the pinned tabs.".into());
    }
    if found.spaces.iter().flat_map(|s| s.pinned.iter().chain(&s.open)).any(|i| widest(i) > here.split_max.max(2)) {
        r.notes.push(format!("A split with more than {} pages keeps them all, but Valerie shows {} at a time.", here.split_max.max(2), here.split_max.max(2)));
    }
    r.partly = !(choices.skip_spaces.is_empty() && choices.favorites && choices.open_tabs && choices.bookmarks && choices.history && choices.passwords && choices.sign_ins);
    rec.receipt = r;
    rec.upto = state.next_id;
    Ok(rec)
}

fn is_folder(i: &Item) -> bool {
    matches!(i, Item::Folder { .. })
}

fn widest(i: &Item) -> usize {
    match i {
        Item::Tab { .. } => 0,
        Item::Folder { children, .. } => children.iter().map(widest).max().unwrap_or(0),
        Item::Split { children, .. } => children.len(),
    }
}

fn has_folder(nodes: &[Node], f: TabId) -> bool {
    nodes.iter().any(|n| matches!(n, Node::Folder { id, children, .. } if *id == f || has_folder(children, f)))
}

fn flat(nodes: &[Node], out: &mut Vec<TabId>) {
    for n in nodes {
        match n {
            Node::Tab { id } => out.push(*id),
            Node::Folder { children, .. } => flat(children, out),
        }
    }
}

/// Every id in it, with what it is: t(ab), f(older), s(plit).
fn ids_of(i: &Item, out: &mut Vec<(String, char)>) {
    match i {
        Item::Tab { id, .. } => out.push((id.clone(), 't')),
        Item::Folder { id, children, .. } => {
            out.push((id.clone(), 'f'));
            children.iter().for_each(|c| ids_of(c, out));
        }
        Item::Split { id, children } => {
            out.push((id.clone(), 's'));
            children.iter().for_each(|c| ids_of(c, out));
        }
    }
}

// ---------------------------------------------------------------- the check

/// A line for each thing, saying how deep it is, so two sidebars can be compared.
fn wanted(items: &[Item], depth: usize, out: &mut Vec<String>) {
    for i in items {
        match i {
            Item::Tab { url, name, .. } => out.push(format!("{depth} {url} {}", name.as_deref().unwrap_or(""))),
            Item::Folder { name, children, .. } => {
                out.push(format!("{depth} folder {name}"));
                wanted(children, depth + 1, out);
            }
            Item::Split { children, .. } => wanted(children, depth, out),
        }
    }
}

fn shown(state: &State, nodes: &[Node], depth: usize, out: &mut Vec<String>) {
    for n in nodes {
        match n {
            Node::Tab { id } => out.push(state.tabs.get(id).map_or_else(|| format!("{depth} missing {id}"), |t| format!("{depth} {} {}", t.url, t.custom_title.as_deref().unwrap_or("")))),
            Node::Folder { name, children, .. } => {
                out.push(format!("{depth} folder {name}"));
                shown(state, children, depth + 1, out);
            }
        }
    }
}

/// Compares Valerie's sidebar with what was read: a space made just now has to be the same line for line, and
/// everything added to one that was there has to be in it.
fn verify(state: &State, plans: &[Plan], row: &[Item], rec: &Record, made_now: &BTreeSet<String>, earlier: &BTreeSet<String>) -> Result<()> {
    for p in plans {
        let name = &rec.spaces[&p.id];
        let Some(i) = state.space_index(name) else { bail!("the space {name:?} is missing") };
        let sp = &state.spaces[i];
        let all = state.order(i, false);
        let mut ids = Vec::new();
        p.pinned.iter().chain(&p.open).for_each(|x| ids_of(x, &mut ids));
        // Made again after the person removed it, it only has what's new.
        if made_now.contains(name) && !ids.iter().any(|(id, _)| earlier.contains(id)) {
            let (mut want, mut have) = (Vec::new(), Vec::new());
            wanted(&p.pinned, 0, &mut want);
            shown(state, &sp.pinned, 0, &mut have);
            if want != have {
                let at = want.iter().zip(&have).position(|(a, b)| a != b).unwrap_or(have.len());
                bail!("the space {name:?} differs from line {at} on ({} lines there, {} here)", want.len(), have.len());
            }
        }
        for (id, _) in ids.iter().filter(|x| x.1 == 't') {
            let Some(t) = rec.seen.get(id) else { bail!("a tab of {name:?} was left out") };
            // One that came earlier may have been removed or moved by the person.
            if !earlier.contains(id) && rec.added.tabs.contains_key(t) && !all.contains(t) {
                bail!("a tab isn't in the space {name:?}");
            }
        }
    }
    let mut ids = Vec::new();
    row.iter().for_each(|x| ids_of(x, &mut ids));
    if let Some((id, _)) = ids.iter().find(|(id, k)| *k == 't' && !rec.seen.contains_key(id)) {
        bail!("the favorite {id} was left out");
    }
    let mut all = BTreeSet::new();
    for id in state.favorites.iter().copied().chain((0..state.spaces.len()).flat_map(|i| state.order(i, false))) {
        if !all.insert(id) && rec.added.tabs.contains_key(&id) {
            bail!("a tab is in the sidebar twice");
        }
    }
    Ok(())
}

// ---------------------------------------------------------------- history

/// Pages take their place by date, but never push out the person's own. Returns how many of `pages` are here now (without
/// their sign-in codes, two of them can be one).
fn history(state: &mut State, pages: &[Visited], added: &mut Added, others: &[Record]) -> usize {
    if state.limits.no_imported_history {
        return 0;
    }
    let theirs = pages_of(others);
    let changed: HashMap<&String, &(u32, u64, u64)> = others.iter().filter(|r| r.held).flat_map(|r| &r.added.history_changed).collect();
    let mut at: HashMap<String, usize> = state.history.iter().enumerate().map(|(i, h)| (h.url.clone(), i)).collect();
    let mut room = state.limits.history.saturating_sub(state.history.len());
    let mut n = 0;
    for p in pages {
        let url = state.kept_address(&p.url);
        if let Some(h) = at.get(&url).and_then(|i| state.history.get_mut(*i)) {
            n += 1;
            let (was, more) = ((h.visits, h.last), p.visits > h.visits || p.last > h.last);
            h.visits = h.visits.max(p.visits);
            h.last = h.last.max(p.last);
            if theirs.get(&url).max(added.history.get(&url)).is_some_and(|last| was.1 <= *last) {
                // Only here because it was imported, so it's this import's, too.
                let last = added.history.entry(url).or_default();
                *last = (*last).max(p.last);
            } else if more {
                // Only how it was before the first import counts, or when the person was last there since.
                let was = changed.get(&url).filter(|c| was.1 <= c.2).map_or(was, |c| (c.0, c.1));
                added.history.remove(&url);
                let c = added.history_changed.entry(url).or_insert((was.0, was.1, was.1));
                if was.1 > c.2 {
                    (c.0, c.1) = was;
                }
                c.2 = h.last;
            }
            continue;
        }
        if room == 0 {
            continue;
        }
        room -= 1;
        n += 1;
        at.insert(url.clone(), state.history.len());
        added.history.insert(url.clone(), p.last);
        state.history.push(HistoryEntry { url, title: p.title.clone(), visits: p.visits, last: p.last });
    }
    state.history.sort_by_key(|h| std::cmp::Reverse(h.last));
    n
}

/// The pages that imports brought which aren't kept yet, each with the newest visit that one of them came with.
fn pages_of(others: &[Record]) -> HashMap<String, u64> {
    let mut out: HashMap<String, u64> = HashMap::new();
    for (url, last) in others.iter().filter(|r| r.held).flat_map(|r| &r.added.history) {
        let e = out.entry(url.clone()).or_default();
        *e = (*e).max(*last);
    }
    out
}

// ---------------------------------------------------------------- taking it back

/// Before an import is undone: what another one that isn't kept yet needs of it is that one's from now on. Says whose notes
/// changed.
pub fn hand_over(rec: &mut Record, others: &mut [Record]) -> BTreeSet<String> {
    let mut got = BTreeSet::new();
    for p in rec.added.profiles.clone() {
        let Some(o) = others.iter_mut().find(|o| o.held && o.profiles.values().any(|x| *x == p)) else { continue };
        rec.added.profiles.retain(|x| *x != p);
        rec.overlay.profiles.retain(|x| *x != p);
        for list in [&mut o.added.profiles, &mut o.overlay.profiles] {
            if !list.contains(&p) {
                list.push(p.clone());
            }
        }
        got.insert(o.browser.clone());
    }
    // The built-in spaces stay away as long as any import is in their place.
    if let Some(o) = others.iter_mut().find(|o| rec.overlay.replace && o.held && !o.overlay.spaces.is_empty()) {
        rec.overlay.replace = false;
        o.overlay.replace = true;
        for s in std::mem::take(&mut rec.added.made_way) {
            if !o.added.made_way.iter().any(|x| x.name == s.name) {
                o.added.made_way.push(s);
            }
        }
        got.insert(o.browser.clone());
    }
    got
}

/// An import was kept, so what it `added` is the person's, also when `other` brought it as well. `order` is that of the spaces
/// now. True when something changed.
pub fn kept(added: &Added, other: &mut Record, order: &[String]) -> bool {
    if !other.held {
        return false;
    }
    let size = |a: &Added| (a.sites.len(), a.logins.len(), a.history.len());
    let before = size(&other.added);
    other.added.sites.retain(|s| !added.sites.contains(s));
    other.added.logins.retain(|l| !added.logins.iter().any(|x| same_login(x, l)));
    other.added.history.retain(|url, _| !added.history.contains_key(url));
    // The kept spaces are in the settings now and would come first.
    let place = other.overlay.order.is_empty() && !other.overlay.spaces.is_empty();
    if place {
        other.overlay.order = order.to_vec();
    }
    place || before != size(&other.added)
}

pub fn same_login(a: &Login, b: &Login) -> bool {
    (&a.vault, &a.origin, &a.username) == (&b.vault, &b.origin, &b.username)
}

/// Removes what the import added, and nothing else: what one of the `others` brought too stays for that one. Returns the tabs
/// that went, and the profiles that nothing uses now. Passwords and sign-ins are the caller's (`added.logins`, `added.sites`).
/// `own`: the settings have a list of spaces now, so the built-in ones don't come back.
pub fn undo(state: &mut State, rec: &mut Record, others: &[Record], own: bool) -> (Vec<TabId>, Vec<String>) {
    let added = std::mem::take(&mut rec.added);
    if !added.logins.is_empty() {
        rec.file_passwords = 0;
    }
    let active = state.spaces.get(state.active_space).map(|s| s.name.clone());
    // An open tab that the person has taken somewhere else is theirs now.
    let theirs = |state: &State, id: &TabId, url: &String| state.spaces.iter().any(|s| s.today.contains(id)) && state.tabs.get(id).is_some_and(|t| t.url != *url && !t.imported);
    let gone: BTreeSet<TabId> = added.tabs.iter().filter(|(id, url)| state.tabs.contains_key(id) && !theirs(state, id, url)).map(|(id, _)| *id).collect();
    fn prune(nodes: &mut Vec<Node>, tabs: &BTreeSet<TabId>, folders: &BTreeSet<TabId>) {
        for n in nodes.iter_mut() {
            if let Node::Folder { children, .. } = n {
                prune(children, tabs, folders);
            }
        }
        nodes.retain(|n| match n {
            Node::Tab { id } => !tabs.contains(id),
            Node::Folder { id, children, .. } => !(folders.contains(id) && children.is_empty()),
        });
    }
    for s in &mut state.spaces {
        prune(&mut s.pinned, &gone, &added.folders);
        prune(&mut s.kept, &gone, &added.folders);
        s.today.retain(|t| !gone.contains(t));
        if s.active.is_some_and(|t| gone.contains(&t)) {
            s.active = None;
        }
    }
    state.favorites.retain(|t| !gone.contains(t));
    gone.iter().for_each(|t| {
        state.tabs.remove(t);
    });
    state.held_tabs.retain(|t| !gone.contains(t));
    state.tidy_splits();

    let mut stay = BTreeSet::new();
    let names: BTreeSet<&String> = added.spaces.iter().collect();
    let order: Vec<bool> = (0..state.spaces.len()).map(|i| state.order(i, false).is_empty()).collect();
    let mut i = 0;
    state.spaces.retain(|s| {
        i += 1;
        let remove = names.contains(&s.name) && order[i - 1];
        if !remove && names.contains(&s.name) {
            stay.insert(s.name.clone());
        }
        !remove
    });
    state.held_spaces.retain(|n| stay.contains(n) || !names.contains(n));
    let back: Vec<Space> = added.made_way.into_iter().filter(|s| state.space_index(&s.name).is_none() && !(own && !state.spaces.is_empty())).collect();
    state.spaces.splice(0..0, back);
    state.active_space = active.and_then(|n| state.space_index(&n)).unwrap_or(0);

    rec.overlay.spaces.retain(|s| stay.contains(&s.name));
    let used: BTreeSet<String> = state.spaces.iter().filter_map(|s| s.profile.clone()).collect();
    let unused: Vec<String> = added.profiles.iter().filter(|p| !used.contains(*p)).cloned().collect();
    rec.overlay.profiles.retain(|p| used.contains(p));
    // With a space of the person's own left over, the built-in ones come back beside it.
    rec.overlay.replace = false;
    rec.overlay.order.clear();

    // A page that the person has been to since is theirs.
    let theirs = pages_of(others);
    state.history.retain(|h| added.history.get(&h.url).is_none_or(|last| h.last > *last || theirs.contains_key(&h.url)));
    for h in &mut state.history {
        if let (Some(last), Some(other)) = (added.history.get(&h.url), theirs.get(&h.url)) {
            if h.last <= *last {
                h.last = *other;
            }
        }
        if let Some((visits, last, _)) = added.history_changed.get(&h.url).filter(|c| h.last <= c.2) {
            (h.visits, h.last) = (*visits, *last);
        }
    }
    state.history.sort_by_key(|h| std::cmp::Reverse(h.last));
    for id in &added.ids {
        rec.seen.remove(id);
    }
    rec.spaces.retain(|_, n| state.space_index(n).is_some());
    rec.profiles.retain(|_, p| !unused.contains(p));
    if rec.seen.is_empty() {
        // Nothing came before this import, so the next one starts from the beginning, but for a space that stays.
        rec.spaces.retain(|_, n| stay.contains(n));
        let used: BTreeSet<String> = state.spaces.iter().filter(|s| stay.contains(&s.name)).filter_map(|s| s.profile.clone()).collect();
        rec.profiles.retain(|_, p| used.contains(p));
    }
    rec.receipt = Receipt { undone: true, ..Default::default() };
    (gone.into_iter().collect(), unused)
}

// ---------------------------------------------------------------- files

fn dir() -> PathBuf {
    crate::config::data_dir().join("imports")
}

pub fn record(browser: &str) -> Option<Record> {
    if browser.is_empty() || !browser.chars().all(|c| c.is_ascii_lowercase()) {
        return None;
    }
    let path = dir().join(format!("{browser}.json"));
    let text = std::fs::read(&path).ok()?;
    match serde_json::from_slice(&text) {
        Ok(r) => Some(r),
        Err(e) => {
            crate::log::line("import", format!("couldn't read {}: {e}", path.display()));
            None
        }
    }
}

/// There was no import after all.
pub fn forget(browser: &str) -> Result<()> {
    match std::fs::remove_file(dir().join(format!("{browser}.json"))) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e.into()),
        _ => Ok(()),
    }
}

/// All of them, the oldest first.
pub fn records() -> Vec<Record> {
    let mut all: Vec<Record> = std::fs::read_dir(dir()).into_iter().flatten().flatten().filter_map(|e| record(e.path().file_name()?.to_str()?.strip_suffix(".json")?)).collect();
    all.sort_by(|a, b| a.at.cmp(&b.at).then_with(|| a.browser.cmp(&b.browser)));
    all
}

/// What came from the other browsers.
pub fn others(browser: &str) -> Vec<Record> {
    records().into_iter().filter(|r| r.browser != browser).collect()
}

impl Record {
    /// Saved whole or not at all, for this user only: it lists the sites and names of brought logins.
    pub fn save(&self) -> Result<()> {
        std::fs::create_dir_all(dir())?;
        let whole = |path: PathBuf, data: &[u8]| -> Result<()> {
            let tmp = path.with_extension("tmp");
            write_private(&tmp, data)?;
            Ok(std::fs::rename(tmp, path)?)
        };
        whole(dir().join(format!("{}.json", self.browser)), &serde_json::to_vec(self)?)?;
        // Only for reading, so the import doesn't fail over it.
        if let Err(e) = whole(receipt_path(&self.browser), self.receipt_text().as_bytes()) {
            crate::log::line("import", format!("couldn't write the receipt: {e:#}"));
        }
        Ok(())
    }

    /// The receipt in words, for the person's agent. It names sites, never usernames.
    pub fn receipt_text(&self) -> String {
        let (r, name) = (&self.receipt, title(&self.browser));
        if r.undone {
            return format!("The import from {name} was undone.\n");
        }
        let mut out = format!(
            "Import from {name}\n\nCame over: {} of {} tabs, {} of {} folders, {} of {} spaces, {} of {} splits, {} bookmarks, {} of {} pages of history, {} passwords, cookies of {} sites.\n",
            r.here.tabs, r.found.tabs, r.here.folders, r.found.folders, r.here.spaces, r.found.spaces, r.here.splits, r.found.splits, r.bookmarks, r.history, r.history_total, r.passwords, r.sites
        );
        out += match r.secrets.as_str() {
            "done" => "Passwords and sign-ins: done.\n",
            "locked" => "Sign-ins: done. Passwords: still locked in the old browser, see below.\n",
            "working" => "Passwords and sign-ins: still coming.\n",
            "off" => "Passwords and sign-ins: left out by choice.\n",
            "refused" => "Passwords and sign-ins: not brought, because the permission was refused. Only the person can unlock them, on the receipt in Valerie.\n",
            _ => "Passwords and sign-ins: not brought. The person can try again on the receipt in Valerie.\n",
        };
        out += if self.held { "Not kept yet: it can be undone, and it isn't on other devices.\n" } else { "Kept.\n" };
        if r.skipped > 0 {
            out += &format!("{} tabs were left out by the person, or removed from Valerie by them since an earlier import. Leave those out.\n", r.skipped);
        }
        out += "\nWhere things went (space: profile it signs in with)\n";
        r.places.iter().for_each(|(s, p)| out += &format!("- {s}: {p}\n"));
        if !r.left.is_empty() {
            out += "\nCouldn't be moved\n";
            r.left.iter().for_each(|l| out += &format!("- [{}] {}: {}{}\n", l.kind, l.what, l.why, l.link.as_ref().map(|u| format!(" ({u})")).unwrap_or_default()));
        }
        if !r.notes.is_empty() {
            out += "\nWorth knowing\n";
            r.notes.iter().for_each(|n| out += &format!("- {n}\n"));
        }
        out
    }
}

/// The receipt in words, beside the record.
pub fn receipt_path(browser: &str) -> PathBuf {
    dir().join(format!("{browser}-receipt.txt"))
}

pub fn write_private(path: &std::path::Path, data: &[u8]) -> Result<()> {
    use std::io::Write;
    let mut o = std::fs::OpenOptions::new();
    o.write(true).create(true).truncate(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut o, 0o600);
    o.open(path)?.write_all(data)?;
    Ok(())
}

impl Overlay {
    pub fn is_empty(&self) -> bool {
        self.profiles.is_empty() && self.spaces.is_empty()
    }

    /// `spaces` with these after them. One that's in the list already is never overwritten.
    pub fn spaces_on(&self, list: &mut Vec<serde_yaml::Value>) {
        for s in &self.spaces {
            let Ok(v) = serde_yaml::to_value(s) else { continue };
            if !list.iter().any(|x| name_of(x).is_some_and(|n| n.eq_ignore_ascii_case(&s.name))) {
                list.push(v);
            }
        }
        if !self.order.is_empty() {
            list.sort_by_key(|x| self.order.iter().position(|n| Some(n.as_str()) == name_of(x)).unwrap_or(usize::MAX));
        }
    }

    pub fn profiles_on(&self, list: &mut Vec<serde_yaml::Value>) {
        for p in &self.profiles {
            if !list.iter().any(|x| x.get("name").and_then(|n| n.as_str()) == Some(p)) {
                list.push(serde_yaml::Value::Mapping([("name".into(), p.as_str().into())].into_iter().collect()));
            }
        }
    }
}

/// The built-in spaces make way for those of imports: all of them, or the ones whose names are taken, because then it's the
/// import's that is in the sidebar. A list of the person's `own` stays as it is.
pub fn make_way<'a>(list: &mut Vec<serde_yaml::Value>, overlays: impl Iterator<Item = &'a Overlay> + Clone, own: bool) {
    if own {
        return;
    }
    if overlays.clone().any(|o| o.replace && !o.spaces.is_empty()) {
        return list.clear();
    }
    let taken = |n: &str| overlays.clone().flat_map(|o| &o.spaces).any(|s| s.name.eq_ignore_ascii_case(n));
    list.retain(|x| !name_of(x).is_some_and(taken));
}

/// The imports' spaces and profiles onto whole settings, as Config::merged makes them.
pub fn onto(overlays: &[Overlay], settings: &mut serde_yaml::Value, own_spaces: bool) {
    let mut on = |key: &str, f: &dyn Fn(&mut Vec<serde_yaml::Value>)| {
        if let Some(m) = settings.as_mapping_mut() {
            let mut list = m.get(key).and_then(|v| v.as_sequence()).cloned().unwrap_or_default();
            f(&mut list);
            m.insert(key.into(), serde_yaml::Value::Sequence(list));
        }
    };
    if overlays.iter().any(|o| !o.profiles.is_empty()) {
        on("profiles", &|l| overlays.iter().for_each(|o| o.profiles_on(l)));
    }
    if overlays.iter().any(|o| !o.spaces.is_empty()) {
        on("spaces", &|l| {
            make_way(l, overlays.iter(), own_spaces);
            overlays.iter().for_each(|o| o.spaces_on(l));
        });
    }
}

/// The person's own `spaces` list in this config.yaml. The built-in one written out doesn't count.
pub fn own_spaces(text: &str) -> Option<serde_yaml::Value> {
    let list = |t: &str| serde_yaml::from_str::<serde_yaml::Value>(t).ok().and_then(|v| v.get("spaces").cloned()).filter(|v| v.is_sequence());
    list(text).filter(|l| list(crate::config::DEFAULT_YAML).as_ref() != Some(l))
}

fn name_of(v: &serde_yaml::Value) -> Option<&str> {
    v.get("name").and_then(|n| n.as_str())
}

/// Lets `f` change the list of spaces with the imports' own in it. Those stay in the imports' notes; the rest comes back when
/// it changed, for config.yaml.
pub fn edit_spaces(list: Vec<serde_yaml::Value>, own: bool, f: impl FnOnce(&mut Vec<serde_yaml::Value>)) -> Result<Option<Vec<serde_yaml::Value>>> {
    let mut recs: Vec<Record> = records().into_iter().filter(|r| !r.overlay.spaces.is_empty()).collect();
    let mut new_name = None;
    let (rest, changed) = edit(&mut recs, list, own, |all| {
        let before = all.clone();
        f(all);
        new_name = renaming(&before, all);
    })?;
    for r in &recs {
        r.save()?;
    }
    if let Some((old, new)) = new_name {
        renamed(&old, &new);
    }
    Ok(changed.then_some(rest))
}

/// The one space that has another name than before, if that's what changed.
fn renaming(before: &[serde_yaml::Value], after: &[serde_yaml::Value]) -> Option<(String, String)> {
    let mut other = before.iter().zip(after).filter_map(|(b, a)| Some((name_of(b)?, name_of(a)?))).filter(|(b, a)| b != a);
    let (old, new) = other.next().filter(|_| before.len() == after.len())?;
    other.next().is_none().then(|| (old.to_string(), new.to_string()))
}

fn edit(recs: &mut [Record], list: Vec<serde_yaml::Value>, own: bool, f: impl FnOnce(&mut Vec<serde_yaml::Value>)) -> Result<(Vec<serde_yaml::Value>, bool)> {
    if recs.is_empty() {
        let mut list = list;
        f(&mut list);
        return Ok((list, true));
    }
    const FROM: &str = "imported_from";
    let mut before = list;
    make_way(&mut before, recs.iter().map(|r| &r.overlay), own);
    let mut all = before.clone();
    for r in recs.iter_mut() {
        let at = all.len();
        // One whose name the list has by now isn't shown, so it can't be changed either.
        let named = |s: &SpaceConfig| all.iter().any(|x| name_of(x).is_some_and(|n| n.eq_ignore_ascii_case(&s.name)));
        let (hidden, shown) = std::mem::take(&mut r.overlay.spaces).into_iter().partition(named);
        r.overlay.spaces = hidden;
        Overlay { spaces: shown, ..Default::default() }.spaces_on(&mut all);
        all[at..].iter_mut().for_each(|v| v[FROM] = r.browser.as_str().into());
    }
    if let Some(r) = recs.iter().find(|r| !r.overlay.order.is_empty()) {
        Overlay { order: r.overlay.order.clone(), ..Default::default() }.spaces_on(&mut all);
    }
    f(&mut all);
    let order: Vec<String> = all.iter().filter_map(name_of).map(str::to_string).collect();
    let (theirs, rest): (Vec<_>, Vec<_>) = all.into_iter().partition(|v| v.get(FROM).is_some());
    for r in recs.iter_mut() {
        r.overlay.order = order.clone();
        for v in theirs.iter().filter(|v| v[FROM].as_str() == Some(r.browser.as_str())) {
            let mut v = v.clone();
            if let Some(m) = v.as_mapping_mut() {
                m.remove(FROM);
            }
            r.overlay.spaces.push(serde_yaml::from_value(v)?);
        }
    }
    let changed = rest != before;
    Ok((rest, changed))
}

/// Gives a space of an import that isn't kept yet a color. False when it's no such space.
pub fn color(space: &str, theme: &serde_yaml::Value) -> Result<bool> {
    for mut r in records() {
        if let Some(s) = r.overlay.spaces.iter_mut().find(|s| s.name == space) {
            s.theme = serde_yaml::from_value(theme.clone())?;
            r.save()?;
            return Ok(true);
        }
    }
    Ok(false)
}

/// The state file is from before some import (an older copy came back, or Valerie stopped between two saves): that import's
/// tabs aren't in it, and their ids will be given to others.
pub fn fit(state: &mut State) {
    for mut r in records().into_iter().filter(|r| r.upto > state.next_id) {
        crate::log::line("import", format!("the tabs from {} aren't in the saved state, so they're not on the list any more", title(&r.browser)));
        r.forget_from(state.next_id);
        // The settings will make its spaces again, and those still stay on this computer.
        if r.held {
            state.held_spaces.extend(r.added.spaces.iter().cloned());
        }
        if let Err(e) = r.save() {
            crate::log::line("import", format!("couldn't save the import: {e:#}"));
        }
    }
}

impl Record {
    /// `next_id` is the last id that was given out. Splits have none, so they are looked at again.
    fn forget_from(&mut self, next_id: TabId) {
        self.upto = next_id;
        let lost = self.added.tabs.keys().filter(|t| **t > next_id).count();
        if lost > 0 {
            self.receipt.here.tabs = self.receipt.here.tabs.saturating_sub(lost);
            self.receipt.left.push(Left::new("other", if lost == 1 { "1 tab".into() } else { format!("{lost} tabs") }, "Valerie stopped before it had saved everything. Import again, and the rest comes over"));
        }
        self.seen.retain(|_, t| *t != 0 && *t <= next_id);
        self.added.tabs.retain(|t, _| *t <= next_id);
        self.added.folders.retain(|t| *t <= next_id);
        let seen = &self.seen;
        self.added.ids.retain(|i| seen.contains_key(i));
    }
}

/// The spaces and profiles of imports that aren't kept yet.
#[cfg_attr(test, allow(dead_code))]
pub fn overlays() -> Vec<Overlay> {
    if !dir().is_dir() {
        return Vec::new();
    }
    records().into_iter().map(|r| r.overlay).filter(|o| !o.is_empty()).collect()
}

/// A space got another name: an import that comes again still finds it.
pub fn renamed(old: &str, new: &str) {
    for mut r in records() {
        let mut changed = false;
        let shown = r.overlay.spaces.iter_mut().map(|s| &mut s.name).chain(&mut r.overlay.order).chain(r.receipt.places.iter_mut().map(|p| &mut p.0));
        for n in r.spaces.values_mut().chain(&mut r.added.spaces).chain(shown) {
            if n == old {
                *n = new.to_string();
                changed = true;
            }
        }
        if changed {
            if let Err(e) = r.save() {
                crate::log::line("import", format!("couldn't note that a space was renamed: {e:#}"));
            }
        }
    }
}

#[cfg(test)]
#[path = "moving_tests.rs"]
mod tests;
