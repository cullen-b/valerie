//! Reads Ardia's session.json into the common form of moving.rs.
//!
//! Ardia's profiles are its spaces: each has tiles, pinned rows, folders and open tabs, spread over the windows that show it.
//! Every window has its own copy of a profile's pins, so they're put together by their key. The pins of a profile that no
//! window shows wait in `parkedPins`, and the tabs of a last window that was closed in `closedWindows`.
use crate::config::Theme;
use crate::moving::{Count, Found, FoundSpace, Item, Left};
use crate::moving_arc::{colors, symbol, Rgb};
use crate::moving_chromium as chromium;
use anyhow::{bail, Context, Result};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::path::{Path, PathBuf};

pub fn folder() -> Option<PathBuf> {
    if let Some(p) = crate::moving::test_folder("ardia") {
        return Some(p);
    }
    let all = dirs::home_dir()?.join("Library/Application Support");
    // Its folder had another name before the app did.
    ["com.ardia.browser", "com.netnyahoo.browser"].iter().map(|n| all.join(n)).find(|p| p.join("session.json").is_file())
}

pub fn user_data(root: &Path) -> PathBuf {
    root.join("Chromium")
}

pub fn read(root: &Path, key: Option<&chromium::Key>) -> Result<Found> {
    let mut found = sidebar(&session(root)?)?;
    chromium::fill(&mut found, &user_data(root), key);
    Ok(found)
}

/// The session, or Ardia's own newest copy of it when it can't be read.
fn session(root: &Path) -> Result<Value> {
    let good = |v: &Value| !rows(v, "profiles").is_empty() && (v["tabs"].is_array() || v["tabs"].is_object());
    let open = |p: &Path| -> Result<Value> { Ok(serde_json::from_slice(&std::fs::read(p)?)?) };
    let why = match open(&root.join("session.json")) {
        Ok(v) if good(&v) => return Ok(v),
        Ok(_) => anyhow::anyhow!("it has no profiles in it"),
        Err(e) => e,
    };
    let mut copies: Vec<(u64, Value)> = Vec::new();
    for e in std::fs::read_dir(root)?.flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        if name == "session-recovery.json" {
            copies.extend(open(&e.path()).ok().map(|v| (u64::MAX, v)));
        } else if ["session-backup-", "session-premigration-"].iter().any(|p| name.starts_with(p)) {
            copies.extend(open(&e.path()).ok().and_then(|mut v| Some((v["backupAt"].as_f64().unwrap_or(0.0) as u64, v.get_mut("session")?.take()))));
        }
    }
    copies.sort_by_key(|c| std::cmp::Reverse(c.0));
    let copy = copies.into_iter().map(|c| c.1).find(good);
    crate::log::line("import", format!("ardia: session.json can't be used ({why:#}); a copy {}", if copy.is_some() { "can" } else { "can't either" }));
    copy.with_context(|| format!("Valerie couldn't read Ardia's session: {why:#}"))
}

/// A table is a list, or an object by id.
fn rows<'a>(v: &'a Value, key: &str) -> Vec<&'a Value> {
    match &v[key] {
        Value::Array(a) => a.iter().filter(|r| r.is_object()).collect(),
        Value::Object(o) => o.values().filter(|r| r.is_object()).collect(),
        _ => Vec::new(),
    }
}

/// Its tabs. Private ones aren't read, not even to say that they stay behind.
fn tabs(json: &Value) -> Vec<&Value> {
    rows(json, "tabs").into_iter().filter(|t| !text(t, "profileId").starts_with("incognito")).collect()
}

fn text(v: &Value, key: &str) -> String {
    v[key].as_str().unwrap_or_default().trim().to_string()
}

fn ids(v: &Value) -> Vec<String> {
    v.as_array().into_iter().flatten().filter_map(|x| x.as_str().map(str::to_string)).collect()
}

/// The folder in Chromium/ with this profile's logins, bookmarks and history. Two profiles can share one.
fn data_folder(profile: &Value) -> String {
    let id = [text(profile, "dataId"), text(profile, "id")].into_iter().find(|s| !s.is_empty()).unwrap_or_default();
    match id.as_str() {
        "" | "default" => "Default".into(),
        s if s == "Default" || s.starts_with("Profile ") => id,
        _ => format!("Profile {id}"),
    }
}

/// What it is in the sidebar. Versions before 6 said it with three fields.
#[derive(Clone, PartialEq)]
enum Pin {
    No,
    Row,
    Tile(Option<(String, String)>),
}

fn pin(t: &Value) -> Pin {
    let in_folder = |f: &Value| f["id"].as_str().map(|id| (id.to_string(), text(f, "name")));
    match t.get("pin") {
        Some(Value::Object(p)) if p.get("as").and_then(Value::as_str) == Some("row") => Pin::Row,
        Some(p @ Value::Object(_)) => Pin::Tile(in_folder(&p["folder"])),
        Some(_) => Pin::No,
        None if t["pinned"] != json!(true) => Pin::No,
        None if t["pinnedAsRow"] == json!(true) => Pin::Row,
        None => Pin::Tile(in_folder(&t["tileFolder"])),
    }
}

/// The tabs of a split, in order. A slot is one tab or some above each other.
fn panes(s: &Value) -> Vec<String> {
    let id = |v: &Value| v.as_str().map(str::to_string).or_else(|| v.as_u64().map(|n| n.to_string()));
    match s["slots"].as_array() {
        Some(slots) => slots.iter().flat_map(|x| id(&x["tabId"]).into_iter().chain(x["stack"].as_array().into_iter().flatten().filter_map(id)).collect::<Vec<_>>()).collect(),
        None => s["tabIds"].as_array().or(s["ids"].as_array()).into_iter().flatten().filter_map(id).collect(),
    }
}

struct Tab<'a> {
    v: &'a Value,
    id: String,
    /// The same in each window that has a copy of it.
    key: String,
    profile: String,
    pin: Pin,
    /// The folders around it, the outermost first.
    chain: Vec<usize>,
}

struct Group<'a> {
    v: &'a Value,
    id: String,
    key: String,
    tabs: HashSet<String>,
    parent: Option<usize>,
}

/// A window, or what a closed window or a profile without one left behind.
#[derive(Default)]
struct Window<'a> {
    tabs: Vec<Tab<'a>>,
    groups: Vec<Group<'a>>,
    /// Ids of the tabs in each split.
    splits: Vec<Vec<String>>,
    /// A profile's pins while no window shows it: everything in it is pinned, and its folders don't say so.
    parked: bool,
}

fn key(v: &Value, id: &str) -> String {
    v["pinKey"].as_str().filter(|k| !k.is_empty()).unwrap_or(id).to_string()
}

impl Window<'_> {
    /// Finds the folders around each tab. A folder also lists the tabs of the folders in it.
    fn nest(&mut self) {
        let same = |a: &Group, b: &Group| a.v["profileId"] == b.v["profileId"];
        for i in 0..self.groups.len() {
            let parent = self.groups[i].v["parentId"].as_str().and_then(|p| self.groups.iter().position(|g| g.id == p));
            self.groups[i].parent = parent.filter(|p| *p != i && same(&self.groups[i], &self.groups[*p]));
        }
        let chain = |i: usize| -> Vec<usize> {
            let (mut out, mut at) = (vec![i], self.groups[i].parent);
            while let Some(p) = at {
                if out.contains(&p) {
                    // A loop: it stands by itself.
                    return vec![i];
                }
                out.push(p);
                at = self.groups[p].parent;
            }
            out.reverse();
            out
        };
        let chains: Vec<Vec<usize>> = (0..self.groups.len()).map(chain).collect();
        for t in &mut self.tabs {
            let around = |i: &usize| self.groups[*i].tabs.contains(&t.id) && self.groups[*i].v["profileId"].as_str().is_none_or(|p| p == t.profile);
            t.chain = (0..self.groups.len()).filter(around).max_by_key(|i| (chains[*i].len(), std::cmp::Reverse(*i))).map(|i| chains[i].clone()).unwrap_or_default();
        }
    }

    fn pinned(&self, t: &Tab) -> bool {
        self.parked || t.pin != Pin::No || t.chain.first().is_some_and(|g| self.groups[*g].v["pinned"] == json!(true))
    }
}

fn new_tab_page(url: &str) -> bool {
    let url = url.trim_end_matches('/');
    url.is_empty() || ["ardia://newtab", "netnyahoo://newtab", "chrome://newtab", "chrome-native://newtab", "chrome://new-tab-page", "about:blank"].contains(&url)
}

/// Where a pin goes back to, or the page an open tab shows.
fn address(t: &Value, pinned: bool) -> String {
    let home = text(t, "pinnedUrl");
    if pinned && !new_tab_page(&home) { home } else { text(t, "url") }
}

fn sidebar(json: &Value) -> Result<Found> {
    let mut found = Found { browser: "ardia".into(), ..Default::default() };
    let version = json["version"].as_u64().unwrap_or(0);
    if version < 2 {
        bail!("Ardia's session is from a version that Valerie doesn't know ({version})");
    }
    let mut order = ids(&json["profileOrder"]);
    let mut profiles: BTreeMap<String, &Value> = BTreeMap::new();
    match &json["profiles"] {
        Value::Object(all) => profiles.extend(all.iter().map(|(id, p)| (id.clone(), p))),
        _ => profiles.extend(rows(json, "profiles").into_iter().map(|p| (text(p, "id"), p))),
    }
    profiles.retain(|id, _| !id.starts_with("incognito"));
    order.retain(|id| profiles.contains_key(id));
    order.extend(profiles.keys().filter(|id| !order.contains(id)).cloned().collect::<Vec<_>>());
    let mut seen = HashSet::new();
    order.retain(|id| seen.insert(id.clone()));

    let mut left: Vec<Left> = Vec::new();
    let share = json["settings"]["shareTabsAcrossWindows"] == json!(true);
    let windows = windows(json, &profiles, share, &mut left);
    let mut same = 0;
    for id in &order {
        let p = profiles[id];
        let data = data_folder(p);
        let name = Some(text(p, "name")).filter(|n| !n.is_empty()).unwrap_or_else(|| "Personal".into());
        let first = !found.profiles.iter().any(|x| x.0 == data);
        if first {
            // The one whose logins they are names them.
            let owner = order.iter().find(|o| data_folder(&json!({ "id": o })) == data).and_then(|o| profiles.get(o)).map(|o| text(o, "name")).filter(|n| !n.is_empty());
            found.profiles.push((data.clone(), owner.unwrap_or_else(|| name.clone())));
        }
        let mut r = Reader { profile: id, windows: &windows, left: &mut left, same: 0 };
        let (tiles, mut pinned) = r.pins();
        let open = r.open(share);
        same += r.same;
        // Favorites go to the first space of their logins; another space with the same logins has its own.
        if first {
            found.favorites.push((data.clone(), tiles));
        } else {
            pinned.splice(0..0, tiles);
        }
        found.spaces.push(FoundSpace { id: id.clone(), name, profile: data, icon: icon(&p["icon"]), theme: theme(&p["theme"]), pinned, open });
    }
    found.raw = raw(json, &profiles, share);
    found.raw.tabs = found.raw.tabs.saturating_sub(same);

    // Logins that Ardia keeps outside the profile.
    let named = |id: &str| profiles.values().flat_map(|p| p["containers"].as_array().into_iter().flatten()).find(|c| c["id"].as_str() == Some(id)).map(|c| text(c, "name")).filter(|n| !n.is_empty());
    let inside: BTreeSet<String> = windows.iter().flat_map(|w| &w.tabs).filter_map(|t| t.v["containerId"].as_str()).filter(|c| !c.is_empty()).map(str::to_string).collect();
    for c in inside {
        left.push(Left::new("other", format!("Sign-ins of the container {}", named(&c).unwrap_or(c)), "Its tabs came over, but Valerie opens them with the sign-ins of their profile"));
    }
    if windows.iter().flat_map(|w| &w.tabs).any(|t| t.v["engine"].as_str() == Some("webkit")) {
        left.push(Left::new("other", "Sign-ins of the tabs that Ardia showed with WebKit", "Ardia keeps them where Valerie can't read them, so those sites ask you to sign in again"));
    }
    found.left = left;
    Ok(found)
}

/// Every window with what's in it, the one used last first; then what closed windows and hidden profiles left behind.
fn windows<'a>(json: &'a Value, profiles: &BTreeMap<String, &Value>, share: bool, left: &mut Vec<Left>) -> Vec<Window<'a>> {
    let all = rows(json, "windows");
    let mut order = vec![text(json, "focusedWindowId")];
    order.extend(ids(&json["windowOrder"]));
    order.extend(all.iter().map(|w| text(w, "id")));
    let mut done = HashSet::new();
    let (tabs, groups, splits) = (tabs(json), rows(json, "groups"), rows(json, "splits"));
    let mut out = Vec::new();
    for id in order {
        let Some(w) = all.iter().find(|w| text(w, "id") == id).filter(|_| done.insert(id.clone())) else { continue };
        let mut mine: Vec<&Value> = tabs.iter().copied().filter(|t| text(t, "windowId") == id).collect();
        let at: HashMap<String, usize> = ids(&w["tabIds"]).into_iter().enumerate().map(|(i, t)| (t, i)).collect();
        // One that the window doesn't list comes last.
        mine.sort_by_key(|t| at.get(&text(t, "id")).copied().unwrap_or(usize::MAX));
        out.push(Window {
            tabs: mine.into_iter().filter(|t| profiles.contains_key(&text(t, "profileId"))).map(|v| tab(v, text(v, "id"), None)).collect(),
            groups: groups.iter().filter(|g| text(g, "windowId") == id).map(|v| group(v, text(v, "id"), ids(&v["tabIds"]).into_iter().collect())).collect(),
            splits: splits.iter().filter(|s| text(s, "windowId") == id).map(|s| panes(s)).collect(),
            parked: false,
        });
    }
    out.iter_mut().for_each(Window::nest);
    // Open tabs are each window's own, unless the person chose to share them.
    for w in out.iter_mut().filter(|_| !share) {
        let own: Vec<bool> = w.tabs.iter().map(|t| !w.pinned(t)).collect();
        w.tabs.iter_mut().zip(own).filter(|x| x.1).for_each(|(t, _)| t.key.clone_from(&t.id));
    }
    let whole = out.len();
    for t in tabs.iter().filter(|t| !done.contains(&text(t, "windowId")) || !profiles.contains_key(&text(t, "profileId"))) {
        if !new_tab_page(&address(t, true)) {
            left.push(Left::new("tab", [text(t, "customTitle"), text(t, "title"), text(t, "url")].into_iter().find(|s| !s.is_empty()).unwrap_or_default(), "Ardia keeps it in its files but shows it in no window"));
        }
    }
    // Quit after the last window was closed: it comes back when Ardia opens.
    for c in rows(json, "closedWindows").into_iter().filter(|c| c["lastWindow"] == json!(true)) {
        let name = text(c, "id");
        let id = |i: &str| format!("{name}:{i}");
        let all = c["tabs"].as_array().map(Vec::as_slice).unwrap_or_default();
        out.push(Window {
            tabs: all.iter().enumerate().filter(|(_, t)| profiles.contains_key(&text(t, "profileId"))).map(|(i, v)| tab(v, id(&i.to_string()), v["tabId"].as_str())).collect(),
            groups: rows(c, "groups").into_iter().map(|v| group(v, text(v, "id"), v["tabIndexes"].as_array().into_iter().flatten().filter_map(Value::as_u64).map(|i| id(&i.to_string())).collect())).collect(),
            splits: rows(c, "splits").into_iter().map(|s| panes(s).iter().map(|i| id(i)).collect()).collect(),
            parked: false,
        });
    }
    for (profile, p) in json["parkedPins"].as_object().into_iter().flatten().filter(|(id, _)| profiles.contains_key(*id)) {
        let all = rows(p, "tabs");
        out.push(Window {
            tabs: all
                .iter()
                .map(|v| {
                    let mut t = tab(v, text(v, "id"), None);
                    t.profile.clone_from(profile);
                    // What's in no folder and doesn't say how it's pinned is a tile.
                    if t.pin == Pin::No && v["groupId"].is_null() {
                        t.pin = Pin::Tile(None);
                    }
                    t
                })
                .collect(),
            groups: rows(p, "groups").into_iter().map(|v| group(v, text(v, "id"), all.iter().filter(|t| t["groupId"] == v["id"]).map(|t| text(t, "id")).collect())).collect(),
            splits: rows(p, "splits").into_iter().map(panes).collect(),
            parked: true,
        });
    }
    out[whole..].iter_mut().for_each(Window::nest);
    out
}

fn tab<'a>(v: &'a Value, id: String, was: Option<&str>) -> Tab<'a> {
    let key = key(v, was.unwrap_or(&id));
    Tab { v, id, key, profile: text(v, "profileId"), pin: pin(v), chain: Vec::new() }
}

fn group(v: &Value, id: String, tabs: HashSet<String>) -> Group<'_> {
    let key = key(v, &id);
    Group { v, id, key, tabs, parent: None }
}

/// Puts together one profile's part of the sidebar.
struct Reader<'a> {
    profile: &'a str,
    windows: &'a [Window<'a>],
    left: &'a mut Vec<Left>,
    /// Tiles without a key that turned out to be copies of another.
    same: usize,
}

/// One place in a list: the tab as its first window has it, and that window.
type Place<'a> = (&'a Tab<'a>, &'a Window<'a>);

impl<'a> Reader<'a> {
    fn mine(&self, w: &'a Window<'a>, pinned: bool) -> impl Iterator<Item = Place<'a>> {
        let me = self.profile.to_string();
        w.tabs.iter().filter(move |t| t.profile == me && w.pinned(t) == pinned).map(move |t| (t, w))
    }

    fn pins(&mut self) -> (Vec<Item>, Vec<Item>) {
        let known: HashSet<&str> = self.windows.iter().flat_map(|w| &w.tabs).filter_map(|t| t.v["pinKey"].as_str()).collect();
        let look = |t: &Tab| [address(t.v, true), text(t.v, "customTitle"), text(t.v, "customIcon"), text(t.v, "tileLetters")];
        let mut order: Vec<(usize, Place<'a>)> = Vec::new();
        for (n, w) in self.windows.iter().enumerate() {
            let mut last = None;
            for (t, w) in self.mine(w, true).collect::<Vec<_>>() {
                let at = order.iter().position(|(_, (x, _))| x.key == t.key).or_else(|| {
                    // Older versions made copies without saying of what: a tile in another window that is the same in everything.
                    let loose = |x: &Tab| x.v["pinKey"].is_null() && !known.contains(x.key.as_str()) && matches!(x.pin, Pin::Tile(_));
                    let i = order.iter().position(|(m, (x, _))| *m != n && loose(x) && loose(t) && look(x) == look(t))?;
                    self.same += usize::from(!new_tab_page(&address(t.v, true)));
                    Some(i)
                });
                let at = at.unwrap_or_else(|| {
                    // What only this window has follows its neighbor.
                    let at = last.map_or(order.len(), |l: usize| l + 1);
                    order.insert(at, (n, (t, w)));
                    at
                });
                last = Some(at);
            }
        }
        let (tiles, rest): (Vec<Place>, Vec<Place>) = order.into_iter().map(|x| x.1).partition(|(t, _)| matches!(t.pin, Pin::Tile(_)));
        (self.tree(&tiles, true), self.tree(&rest, true))
    }

    fn open(&mut self, share: bool) -> Vec<Item> {
        let mut seen = HashSet::new();
        let all: Vec<Place> = self.windows.iter().flat_map(|w| self.mine(w, false).collect::<Vec<_>>()).filter(|(t, _)| !share || seen.insert(t.key.clone())).collect();
        self.tree(&all, false)
    }

    /// The tabs in their folders and splits. A folder and a split stand where their first tab does.
    fn tree(&mut self, all: &[Place<'a>], pinned: bool) -> Vec<Item> {
        let mut out: Vec<Item> = Vec::new();
        let mut done: HashSet<String> = HashSet::new();
        for (t, w) in all {
            let split = w.splits.iter().find(|s| s.contains(&t.id)).map(Vec::as_slice).unwrap_or_default();
            // Its tabs by their keys: the list can have a copy from another window.
            let keys = split.iter().filter_map(|id| w.tabs.iter().find(|x| x.id == *id && x.profile == self.profile)).map(|x| x.key.as_str());
            let members: Vec<&Place> = keys.filter_map(|k| all.iter().find(|(x, _)| x.key == k)).collect();
            let place = self.place(&mut out, t, w);
            if members.len() < 2 || members.iter().any(|(m, _)| done.contains(&m.key)) {
                if done.insert(t.key.clone()) {
                    place.extend(self.item(t, pinned));
                }
                continue;
            }
            let children: Vec<Item> = members.iter().filter(|(m, _)| done.insert(m.key.clone())).filter_map(|(m, _)| self.item(m, pinned)).collect();
            place.push(Item::Split { id: format!("{}:split:{}", self.profile, members[0].0.key), children });
        }
        out
    }

    /// The list that this tab belongs in, with the folders around it made when they aren't there yet.
    fn place<'o>(&self, out: &'o mut Vec<Item>, t: &Tab, w: &Window) -> &'o mut Vec<Item> {
        let mut path: Vec<(String, String)> = t.chain.iter().map(|g| (format!("{}:folder:{}", self.profile, w.groups[*g].key), text(w.groups[*g].v, "name"))).collect();
        if let Pin::Tile(Some((id, name))) = &t.pin {
            path = vec![(format!("{}:tiles:{id}", self.profile), name.clone())];
        }
        let mut at = out;
        for (id, name) in path {
            let i = at.iter().position(|i| matches!(i, Item::Folder { id: have, .. } if *have == id)).unwrap_or_else(|| {
                at.push(Item::Folder { id, name: if name.is_empty() { "Folder".into() } else { name }, children: Vec::new() });
                at.len() - 1
            });
            let Item::Folder { children, .. } = &mut at[i] else { unreachable!("it was just found or made") };
            at = children;
        }
        at
    }

    fn item(&mut self, t: &Tab, pinned: bool) -> Option<Item> {
        let url = address(t.v, pinned);
        if new_tab_page(&url) {
            return None;
        }
        // A copy in another window can have the title that this one hasn't loaded yet.
        let copies = || self.windows.iter().flat_map(|w| &w.tabs).filter(|x| x.key == t.key && x.profile == t.profile);
        let find = |k: &str| Some(text(t.v, k)).filter(|s| !s.is_empty()).or_else(|| copies().map(|x| text(x.v, k)).find(|s| !s.is_empty()));
        let name = find("customTitle");
        let title = name.clone().or_else(|| find("title")).unwrap_or_default();
        if let Some(why) = chromium::no_page(&url, "ardia") {
            self.left.push(Left::new("tab", if title.is_empty() { url } else { title }, why));
            return None;
        }
        Some(Item::Tab { id: format!("{}:{}", self.profile, t.key), url, title, name })
    }
}

/// Counts the file by itself: each key once, wherever it is.
fn raw(json: &Value, profiles: &BTreeMap<String, &Value>, share: bool) -> Count {
    let (all, groups) = (tabs(json), rows(json, "groups"));
    let windows: HashSet<String> = rows(json, "windows").iter().map(|w| text(w, "id")).collect();
    let (mut tabs, mut folders, mut splits) = (BTreeSet::new(), BTreeSet::new(), BTreeSet::new());
    let mut by_id: HashMap<String, (String, String)> = HashMap::new();
    let pinned_group = |g: &Value| {
        let mut at = g;
        for _ in 0..groups.len() {
            match groups.iter().find(|p| p["id"] == at["parentId"] && p["windowId"] == at["windowId"] && p["profileId"] == at["profileId"]) {
                Some(p) => at = p,
                None => break,
            }
        }
        at["pinned"] == json!(true)
    };
    let mut in_group: HashMap<&str, bool> = HashMap::new();
    for g in &groups {
        let pinned = pinned_group(g);
        g["tabIds"].as_array().into_iter().flatten().filter_map(Value::as_str).for_each(|t| *in_group.entry(t).or_default() |= pinned);
    }
    for t in &all {
        let (id, p) = (text(t, "id"), text(t, "profileId"));
        let pinned = pin(t) != Pin::No || in_group.get(id.as_str()).copied().unwrap_or(false);
        let shown = profiles.contains_key(&p) && windows.contains(&text(t, "windowId"));
        let k = if shown && (pinned || share) { key(t, &id) } else { id.clone() };
        if shown {
            by_id.insert(id.clone(), (p.clone(), key(t, &id)));
            if let Pin::Tile(Some((f, _))) = pin(t) {
                folders.insert((p.clone(), format!("tiles {f}")));
            }
        }
        if !new_tab_page(&address(t, pinned || !shown)) {
            tabs.insert((p, k));
        }
    }
    for g in &groups {
        if ids(&g["tabIds"]).iter().any(|t| by_id.get(t).is_some_and(|x| g["profileId"].as_str().is_none_or(|p| p == x.0)) && all.iter().any(|x| text(x, "id") == *t && x["windowId"] == g["windowId"])) {
            folders.insert((text(g, "profileId"), key(g, &text(g, "id"))));
        }
    }
    let mut split = |members: Vec<(String, String)>| {
        if members.len() > 1 {
            let mut m = members;
            m.sort();
            splits.insert(m);
        }
    };
    rows(json, "splits").into_iter().for_each(|s| split(panes(s).iter().filter_map(|t| by_id.get(t).cloned()).collect()));
    for c in rows(json, "closedWindows").into_iter().filter(|c| c["lastWindow"] == json!(true)) {
        let list = c["tabs"].as_array().map(Vec::as_slice).unwrap_or_default();
        let own = |i: usize| list.get(i).filter(|t| profiles.contains_key(&text(t, "profileId"))).map(|t| (text(t, "profileId"), key(t, t["tabId"].as_str().unwrap_or(&format!("{}:{i}", text(c, "id"))))));
        tabs.extend((0..list.len()).filter(|i| !new_tab_page(&address(&list[*i], false))).filter_map(own));
        for g in rows(c, "groups") {
            let of = g["tabIndexes"].as_array().into_iter().flatten().filter_map(Value::as_u64).find_map(|i| own(i as usize));
            folders.extend(of.map(|t| (t.0, key(g, &text(g, "id")))));
        }
        rows(c, "splits").into_iter().for_each(|s| split(panes(s).iter().filter_map(|i| own(i.parse().ok()?)).collect()));
    }
    for (p, parked) in json["parkedPins"].as_object().into_iter().flatten().filter(|(id, _)| profiles.contains_key(*id)) {
        for t in rows(parked, "tabs") {
            let k = key(t, &text(t, "id"));
            if !new_tab_page(&address(t, true)) {
                tabs.insert((p.clone(), k));
            }
            if let Pin::Tile(Some((f, _))) = pin(t) {
                folders.insert((p.clone(), format!("tiles {f}")));
            }
            // Its folder and those around it.
            let mut at = t["groupId"].clone();
            for _ in 0..50 {
                let Some(g) = rows(parked, "groups").into_iter().find(|g| !at.is_null() && g["id"] == at) else { break };
                folders.insert((p.clone(), key(g, &text(g, "id"))));
                at = g["parentId"].clone();
            }
        }
        rows(parked, "splits").into_iter().for_each(|s| split(panes(s).into_iter().map(|k| (p.clone(), k)).collect()));
    }
    Count { tabs: tabs.len(), folders: folders.len(), splits: splits.len(), spaces: profiles.len() }
}

fn icon(v: &Value) -> Option<String> {
    let s = v.as_str().map(str::trim).filter(|s| !s.is_empty())?;
    match s.strip_prefix("symbol:") {
        Some(name) => symbol(name),
        None => Some(s.to_string()).filter(|s| !s.starts_with("data:") && s.chars().count() <= 16),
    }
}

fn theme(v: &Value) -> Option<Theme> {
    let color = |c: &Value| -> Option<Rgb> { Some([c["r"].as_f64()?, c["g"].as_f64()?, c["b"].as_f64()?].map(|n| n.clamp(0.0, 1.0))) };
    let base: Vec<Rgb> = v["stops"].as_array()?.iter().filter_map(|s| color(&s["color"])).collect();
    let is_light = match v["mode"].as_str() {
        Some("light") => Some(true),
        Some("dark") => Some(false),
        _ => None,
    };
    colors(&base, is_light, v["intensity"].as_f64())
}

#[cfg(test)]
#[path = "moving_ardia_tests.rs"]
mod tests;
