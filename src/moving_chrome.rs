//! Reads Chrome, and the browsers that keep their windows the way it does, into the common form of moving.rs. They have no
//! spaces, so each profile becomes one: its pinned tabs, its groups as folders, and the tabs of its windows one after another.
//! A window that the person gave a name is a space of its own. Vivaldi's workspaces are spaces, too (moving_vivaldi.rs).
use crate::moving::{title, Count, Found, FoundSpace, Item, Left};
use crate::moving_chromium as chromium;
use crate::moving_edge as edge;
use crate::moving_leveldb as leveldb;
use crate::moving_sessions::{self as sessions, Group, Own, Session, Tab, Token};
use crate::moving_vivaldi as vivaldi;
use anyhow::{bail, Result};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::path::{Path, PathBuf};

pub fn folder(browser: &str) -> Option<PathBuf> {
    crate::moving::test_folder(browser).or_else(|| crate::import::chromium_folder(browser))
}

/// Whether the tabs of any profile can only be read with the key.
pub fn locks_tabs(data: &Path) -> bool {
    chromium::profile_folders(data).iter().any(|p| sessions::locks_tabs(&data.join(p)))
}

/// The profiles in use, each with the name that the browser shows for it.
fn profiles(data: &Path) -> Vec<(String, String)> {
    let state: Value = std::fs::read(data.join("Local State")).ok().and_then(|t| serde_json::from_slice(&t).ok()).unwrap_or_default();
    let known = &state["profile"]["info_cache"];
    let word = |k: &str, field: &str| known[k][field].as_str().map(str::trim).unwrap_or_default().to_string();
    let used = |k: &String| ["Login Data", "Bookmarks", "EncryptedBookmarks2", "History", "Sessions", "Sessions_Encrypted"].iter().any(|f| data.join(k).join(f).exists());
    // One that isn't in the list was deleted.
    let mut keys: Vec<String> = chromium::profile_folders(data).into_iter().filter(used).collect();
    // A new browser may not have written the list yet.
    if keys.iter().any(|k| known[k].is_object()) {
        keys.retain(|k| known[k].is_object());
    }
    let mut out: Vec<(String, String)> = Vec::new();
    for k in keys {
        let (given, person) = (word(&k, "name"), word(&k, "gaia_given_name"));
        let stock = given.is_empty() || chromium::is_stock_name(&given);
        let mut name = match (stock, person.is_empty()) {
            (false, _) => given,
            (true, false) => person,
            (true, true) if out.is_empty() => "Personal".into(),
            (true, true) if given.is_empty() => k.clone(),
            _ => given,
        };
        // The same person at home and at work.
        let company = Some(word(&k, "hosted_domain")).filter(|d| d.contains('.'));
        if let Some(d) = company.filter(|_| out.iter().any(|x| x.1 == name)) {
            name = format!("{name} ({d})");
        }
        out.push((k, name));
    }
    out
}

pub fn read(browser: &str, data: &Path, key: Option<&chromium::Key>) -> Result<Found> {
    let mut found = Found { browser: browser.into(), profiles: profiles(data), ..Default::default() };
    if found.profiles.is_empty() {
        bail!("Valerie found no profile of {}'s", title(browser));
    }
    let mut lists: Vec<(String, Vec<Item>)> = Vec::new();
    let mut together = 0;
    for (k, name) in found.profiles.clone() {
        let folder = data.join(&k);
        let session = sessions::read(&folder, browser, key).unwrap_or_else(|e| {
            found.left.push(Left::new("other", format!("Open tabs of the profile {name}"), format!("Valerie couldn't read them: {e:#}")));
            None
        });
        let mut r = Reader::new(browser, &k);
        let mut session = session.unwrap_or_default();
        if browser == "vivaldi" {
            vivaldi::arrange(&mut session, &vivaldi::workspaces(&folder));
        }
        if session.older && session.windows.iter().any(|w| w.kind == 0) {
            found.notes.push(format!("{} has no page open in the profile {name}, so its tabs from the time before came over.", title(browser)));
        }
        if !session.lost.is_empty() {
            let n = session.lost.len();
            let (what, it) = if n == 1 { ("1 open tab".into(), "it") } else { (format!("{n} open tabs"), "each") };
            r.left.push(Left::new("other", what, format!("{} didn't write down which page {it} shows", title(browser))));
        }
        let (spaces, count) = r.windows(&session);
        together = together.max(session.windows.iter().filter(|w| w.kind == 0 && w.name.is_empty() && w.own.is_none()).count());
        found.spaces.extend(spaces);
        found.raw = Count { tabs: found.raw.tabs + count.tabs, folders: found.raw.folders + count.folders, splits: found.raw.splits + count.splits, spaces: found.spaces.len() };
        let shut = r.left_tabs();
        let mut more = r.saved(&folder).unwrap_or_else(|e| {
            r.left.push(Left::new("other", format!("Closed tab groups and the reading list of the profile {name}"), format!("Valerie couldn't read them: {e:#}")));
            Vec::new()
        });
        if browser == "vivaldi" {
            more.extend(r.vivaldi(&folder));
        }
        if browser == "edge" {
            more.extend(r.edge(&folder));
        }
        // The count is of what was open, so a page that stays behind from somewhere else is counted on both sides.
        found.raw.tabs += r.left_tabs() - shut;
        lists.push((k.clone(), more));
        found.left.append(&mut r.left);
    }
    if together > 1 {
        let which = if found.spaces.iter().any(|s| s.id.starts_with("workspace:")) { "The tabs outside your workspaces".into() } else { format!("The tabs of your {} windows", title(browser)) };
        found.notes.push(format!("{which} are in one space for each profile, window by window."));
    }
    chromium::fill(&mut found, data, key);
    for (k, more) in lists {
        if let Some(b) = found.bookmarks.iter_mut().find(|b| b.0 == k) {
            b.1.extend(more);
        }
    }
    Ok(found)
}

pub struct Reader<'a> {
    browser: &'a str,
    profile: &'a str,
    pub left: Vec<Left>,
    /// The space, saved group or saved session that's being read. The same page can be in several, and each counts by itself.
    pub place: String,
    /// How often each address or name came, because the browser numbers its tabs anew each time it starts.
    seen: HashMap<String, usize>,
    groups: HashMap<Token, (String, String)>,
    /// Saved groups that are open.
    used: BTreeSet<String>,
}

const COLORS: [&str; 9] = ["Grey", "Blue", "Red", "Yellow", "Green", "Pink", "Purple", "Cyan", "Orange"];

pub fn group_name(title: &str, color: usize) -> String {
    match title.trim() {
        "" => COLORS.get(color).map_or("Group".into(), |c| format!("{c} Group")),
        t => t.to_string(),
    }
}

impl<'a> Reader<'a> {
    pub fn new(browser: &'a str, profile: &'a str) -> Self {
        Self { browser, profile, left: Vec::new(), place: String::new(), seen: HashMap::new(), groups: HashMap::new(), used: BTreeSet::new() }
    }

    /// How many tabs stay behind so far.
    pub fn left_tabs(&self) -> usize {
        self.left.iter().filter(|l| l.kind == "tab").count()
    }

    /// An id that's the same when the browser is read again.
    pub fn id(&mut self, what: String) -> String {
        let what = if self.place.is_empty() { what } else { format!("{}/{what}", self.place) };
        let n = self.seen.entry(what.clone()).or_default();
        *n += 1;
        format!("{}:{what}:{n}", self.profile)
    }

    /// The spaces of this profile, and how much its file has apart from what's empty.
    pub fn windows(&mut self, s: &Session) -> (Vec<FoundSpace>, Count) {
        let mut all = vec![FoundSpace { id: format!("profile:{}", self.profile), profile: self.profile.into(), ..Default::default() }];
        let mut raw = Count { tabs: s.raw.0, folders: s.raw.1, splits: s.raw.2, spaces: 0 };
        let around = self.place.clone();
        for w in &s.windows {
            if w.kind != 0 {
                for t in &w.tabs {
                    self.left.push(self.lost(t, "It was open in a small window of its own, not in a tab"));
                }
                continue;
            }
            let named = || (!w.name.is_empty()).then(|| Own { id: format!("window:{}:{}", self.profile, w.name), name: w.name.clone(), ..Default::default() });
            let i = match w.own.clone().or_else(named) {
                None => 0,
                Some(own) => all.iter().position(|s| s.id == own.id).unwrap_or_else(|| {
                    all.push(FoundSpace { id: own.id, name: own.name, icon: own.icon, profile: own.profile.unwrap_or_else(|| self.profile.into()), theme: own.theme, ..Default::default() });
                    all.len() - 1
                }),
            };
            self.place = if i == 0 { around.clone() } else { format!("{around}/{}", all[i].id) };
            let pinned = self.tabs(s, w.tabs.iter().filter(|t| t.pinned).collect(), &mut raw);
            let open = self.tabs(s, w.tabs.iter().filter(|t| !t.pinned).collect(), &mut raw);
            all[i].pinned.extend(pinned);
            all[i].open.extend(open);
        }
        self.place = around;
        // Everything is in a space of its own.
        if all.len() > 1 && all[0].pinned.is_empty() && all[0].open.is_empty() {
            all.remove(0);
        }
        (all, raw)
    }

    fn lost(&self, t: &Tab, why: impl Into<String>) -> Left {
        let mut l = Left::new("tab", if t.title.is_empty() { &t.url } else { &t.title }, why);
        l.link = Some(t.url.clone()).filter(|u| u.starts_with("http"));
        l
    }

    /// Tabs in order, with a group where its first tab is and split tabs together.
    fn tabs(&mut self, s: &Session, tabs: Vec<&Tab>, raw: &mut Count) -> Vec<Item> {
        let mut out: Vec<Item> = Vec::new();
        let mut at = 0;
        while at < tabs.len() {
            let t = tabs[at];
            let same = |x: &&&Tab| t.split.is_some() && x.split == t.split && x.group == t.group;
            let n = tabs[at..].iter().take_while(same).count().max(1);
            let mut items: Vec<Item> = tabs[at..at + n].iter().filter_map(|t| self.tab(t, raw)).collect();
            at += n;
            if n > 1 {
                if items.len() > 1 {
                    let id = items.iter().map(|i| if let Item::Tab { id, .. } = i { id.as_str() } else { "" }).collect::<Vec<_>>().join("|");
                    items = vec![Item::Split { id: format!("split:{id}"), children: items }];
                } else {
                    raw.splits = raw.splits.saturating_sub(1);
                }
            }
            let Some(g) = t.group else {
                out.extend(items);
                continue;
            };
            let (id, name) = self.group(g, s.groups.get(&g));
            match out.iter_mut().find_map(|i| if let Item::Folder { id: have, children, .. } = i { (*have == id).then_some(children) } else { None }) {
                Some(children) => children.extend(items),
                None => out.push(Item::Folder { id, name, children: items }),
            }
        }
        // A group with nothing but empty tabs isn't worth a folder.
        let all = out.len();
        out.retain(|i| !matches!(i, Item::Folder { children, .. } if children.is_empty()));
        raw.folders = raw.folders.saturating_sub(all - out.len());
        out
    }

    fn group(&mut self, token: Token, about: Option<&Group>) -> (String, String) {
        if let Some(g) = self.groups.get(&token) {
            return g.clone();
        }
        let (name, saved) = about.map_or(("Group".into(), ""), |g| (group_name(&g.title, g.color as usize), g.saved.as_str()));
        let id = if saved.is_empty() { self.id(format!("group:{name}")) } else { format!("{}:group:{saved}", self.profile) };
        self.used.insert(saved.to_string());
        self.groups.insert(token, (id.clone(), name.clone()));
        (id, name)
    }

    fn tab(&mut self, t: &Tab, raw: &mut Count) -> Option<Item> {
        if sessions::new_tab_page(&t.url) {
            raw.tabs = raw.tabs.saturating_sub(1);
            return None;
        }
        if let Some(why) = chromium::no_page(&t.url, self.browser) {
            self.left.push(self.lost(t, why));
            return None;
        }
        // A pinned tab is known by its site: it's the same one when it shows another page there.
        let what = if t.pinned { format!("pin:{}", Some(crate::filters::host_of(&t.url)).filter(|h| !h.is_empty()).unwrap_or(&t.url)) } else { format!("tab:{}", t.url) };
        Some(Item::Tab { id: self.id(what), url: t.url.clone(), title: t.title.clone(), name: Some(t.name.clone()).filter(|n| !n.is_empty()) })
    }

    /// Groups that are put away, and the reading list. Both come as folders among the bookmarks.
    fn saved(&mut self, profile: &Path) -> Result<Vec<Item>> {
        let folder = profile.join("Sync Data/LevelDB");
        if !folder.join("CURRENT").is_file() {
            return Ok(Vec::new());
        }
        // A signed-in account's are kept apart from this computer's.
        const KINDS: [&str; 6] = ["saved_tab_group-dt-", "shared_tab_group_data-dt-", "reading_list-dt-", "A-saved_tab_group-dt-", "A-shared_tab_group_data-dt-", "A-reading_list-dt-"];
        let all = leveldb::read(&folder, &KINDS)?;
        let of = |kind: &str| all.iter().filter(|(k, _)| k.strip_prefix("A-").unwrap_or(k).starts_with(kind)).map(|x| x.1.as_slice()).collect::<Vec<_>>();

        // A person's own groups and shared ones say the same with other numbers.
        let mut groups: BTreeMap<String, (u64, String)> = BTreeMap::new();
        let mut tabs: Vec<(String, u64, String, String)> = Vec::new();
        for v in of(KINDS[0]).into_iter().filter_map(|v| leveldb::message(v, 2)) {
            if let Some(g) = leveldb::message(v, 4) {
                let color = leveldb::count(g, 3).unwrap_or(0) as usize;
                groups.insert(leveldb::words(v, 1), (leveldb::count(g, 1).unwrap_or(u64::MAX), group_name(&leveldb::words(g, 2), color.wrapping_sub(1))));
            } else if let Some(t) = leveldb::message(v, 5) {
                tabs.push((leveldb::words(t, 1), leveldb::count(t, 2).unwrap_or(u64::MAX), leveldb::words(t, 3), leveldb::words(t, 4)));
            }
        }
        for v in of(KINDS[1]).into_iter().filter_map(|v| leveldb::message(v, 1)) {
            if let Some(g) = leveldb::message(v, 3) {
                let color = leveldb::count(g, 2).unwrap_or(0) as usize;
                groups.insert(leveldb::words(v, 1), (u64::MAX, group_name(&leveldb::words(g, 1), color.wrapping_sub(1))));
            } else if let Some(t) = leveldb::message(v, 4) {
                tabs.push((leveldb::words(t, 4), u64::MAX, leveldb::words(t, 1), leveldb::words(t, 2)));
            }
        }
        tabs.sort_by_key(|t| t.1);
        let mut order: Vec<(&String, &(u64, String))> = groups.iter().filter(|g| !self.used.contains(g.0)).collect();
        order.sort_by_key(|g| g.1 .0);
        let mut closed = Vec::new();
        for (guid, (_, name)) in order {
            self.place = format!("group:{guid}");
            let mine = tabs.iter().filter(|t| t.0 == *guid).map(|(_, _, url, title)| Tab::new(url.clone(), title.clone(), false)).collect::<Vec<_>>();
            let children: Vec<Item> = mine.iter().filter_map(|t| self.tab(t, &mut Count::default())).collect();
            if !children.is_empty() {
                closed.push(Item::Folder { id: format!("{}:group:{guid}", self.profile), name: name.clone(), children });
            }
        }
        self.place.clear();
        let folder = |what: &str, name: &str, children: Vec<Item>| (!children.is_empty()).then(|| Item::Folder { id: format!("{}:{what}", self.profile), name: name.into(), children });

        // The newest first, as the browser shows them.
        let mut pages: Vec<(u64, String, String, bool)> = of(KINDS[2]).into_iter().map(|v| (leveldb::count(v, 5).or(leveldb::count(v, 4)).unwrap_or(0), leveldb::words(v, 3), leveldb::words(v, 2), leveldb::count(v, 6) == Some(1))).filter(|p| !p.1.is_empty()).collect();
        pages.sort_by_key(|p| std::cmp::Reverse(p.0));
        let mut had = BTreeSet::new();
        pages.retain(|p| had.insert(p.1.clone()));
        let part = |read: bool| pages.iter().filter(|p| p.3 == read).map(|(_, url, title, _)| Item::Tab { id: format!("{}:reading:{url}", self.profile), url: url.clone(), title: title.clone(), name: None }).collect::<Vec<_>>();
        let reading = part(false).into_iter().chain(folder("reading list:read", "Pages You've Read", part(true))).collect();
        Ok([folder("closed groups", "Closed Groups", closed), folder("reading list", "Reading List", reading)].into_iter().flatten().collect())
    }

    /// Collections, as folders among the bookmarks.
    fn edge(&mut self, folder: &Path) -> Vec<Item> {
        let (all, others) = edge::collections(folder).unwrap_or_else(|e| {
            self.left.push(Left::new("other", "Collections", format!("Valerie couldn't read them: {e:#}")));
            Default::default()
        });
        if others > 0 {
            self.left.push(Left::new("other", if others == 1 { "1 note or picture in a collection".into() } else { format!("{others} notes and pictures in collections") }, "Only the pages in a collection can come over"));
        }
        for name in edge::workspaces(folder) {
            self.left.push(Left::new("other", format!("The workspace {name}"), "Edge keeps the tabs of a workspace in your Microsoft account. If it was open in a window, they came over with that window"));
        }
        let page = |r: &mut Self, (title, url): (String, String)| Item::Tab { id: r.id(format!("collected:{url}")), url, name: Some(title.clone()).filter(|t| !t.is_empty()), title };
        let folders: Vec<Item> = all.into_iter().filter(|c| !c.pages.is_empty()).map(|c| {
            self.place = format!("collection:{}", c.id);
            let children = c.pages.into_iter().map(|p| page(self, p)).collect();
            self.place.clear();
            Item::Folder { id: format!("{}:collection:{}", self.profile, c.id), name: c.name, children }
        }).collect();
        if folders.is_empty() { Vec::new() } else { vec![Item::Folder { id: format!("{}:collections", self.profile), name: "Collections".into(), children: folders }] }
    }

    /// Web panels and saved sessions, as folders among the bookmarks. The notes stay behind.
    fn vivaldi(&mut self, folder: &Path) -> Vec<Item> {
        let mut out = Vec::new();
        let panels: Vec<Item> = vivaldi::panels(folder).into_iter().map(|(title, url)| Item::Tab { id: self.id(format!("panel:{url}")), url, title: title.clone(), name: Some(title).filter(|t| !t.is_empty()) }).collect();
        if !panels.is_empty() {
            out.push(Item::Folder { id: format!("{}:panels", self.profile), name: "Web Panels".into(), children: panels });
        }
        let mut sessions = Vec::new();
        for saved in vivaldi::saved(folder) {
            let mut s = match sessions::read_file(&saved.file, self.browser) {
                Ok(s) => s,
                Err(e) => {
                    self.left.push(Left::new("other", format!("The saved session {}", saved.name), format!("Valerie couldn't read it: {e:#}")));
                    continue;
                }
            };
            vivaldi::arrange(&mut s, &saved.spaces);
            // Its stacks have the same ids as the ones that are open.
            self.groups.clear();
            self.place = format!("session:{}", saved.name);
            s.groups.values_mut().for_each(|g| g.saved.clear());
            let (spaces, _) = self.windows(&s);
            let mut children = Vec::new();
            for space in spaces {
                let tabs: Vec<Item> = space.pinned.into_iter().chain(space.open).collect();
                match space.name.as_str() {
                    "" => children.extend(tabs),
                    _ if tabs.is_empty() => {}
                    name => children.push(Item::Folder { id: self.id(format!("saved:{name}")), name: name.into(), children: tabs }),
                }
            }
            self.place.clear();
            if !children.is_empty() {
                sessions.push(Item::Folder { id: self.id(format!("session:{}", saved.name)), name: saved.name, children });
            }
        }
        if !sessions.is_empty() {
            out.push(Item::Folder { id: format!("{}:sessions", self.profile), name: "Saved Sessions".into(), children: sessions });
        }
        let notes = vivaldi::notes(folder);
        if notes > 0 {
            self.left.push(Left::new("other", if notes == 1 { "1 note".into() } else { format!("{notes} notes") }, format!("Valerie has no notes. Yours are still in {}", title(self.browser))));
        }
        out
    }
}

#[cfg(test)]
#[path = "moving_chrome_tests.rs"]
pub mod tests;
