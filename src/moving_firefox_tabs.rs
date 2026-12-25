//! Reads Firefox's windows, containers and profiles into the common form of moving.rs. Firefox has no spaces, so each profile
//! becomes one, as for Chrome (moving_chrome.rs). Tabs in a container go to a space of the container's, because its sign-ins
//! are its own. Bookmarks, passwords and cookies are read by moving_firefox.rs.
use crate::moving::{Count, Found, Item, Left};
use crate::moving_arc::{colors, symbol, Rgb};
use crate::moving_chrome::Reader;
use crate::moving_firefox::{self as firefox, Page};
use crate::moving_sessions::{Group, Own, Session, Tab, Token, Window};
use anyhow::{bail, Result};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::path::{Path, PathBuf};

/// A profile that nobody opened for this long only gets a line on the receipt, unless it's the one that Firefox opens.
const OLD_DAYS: u64 = 365;

pub struct Profile {
    pub name: String,
    pub folder: PathBuf,
}

/// The profiles in use, the one that Firefox opens first, and the names of those that weren't opened for long.
pub fn folders() -> Option<(Vec<Profile>, Vec<String>)> {
    let root = match crate::moving::test_folder("firefox") {
        Some(p) => p,
        None => dirs::home_dir()?.join("Library/Application Support/Firefox"),
    };
    let (mut all, mut old) = (Vec::new(), Vec::new());
    for (name, folder) in firefox::profiles(&root) {
        let days = firefox::last_used(&folder).and_then(|t| t.elapsed().ok()).map_or(0, |d| d.as_secs() / 86400);
        if all.is_empty() || days < OLD_DAYS {
            all.push(Profile { name, folder });
        } else {
            old.push(name);
        }
    }
    (!all.is_empty()).then_some((all, old))
}

/// How a container of a profile is called in `Found`. 0 is what's outside all of them.
pub fn key(profile: &Path, container: u32) -> String {
    format!("{}|{container}", profile.file_name().unwrap_or_default().to_string_lossy())
}

pub fn read(profiles: &[Profile], old: &[String]) -> Result<Found> {
    if profiles.is_empty() {
        bail!("Valerie found no profile of Firefox's");
    }
    let mut found = Found { browser: "firefox".into(), ..Default::default() };
    let (mut together, mut hidden, mut contained) = (0, false, false);
    let mut names: BTreeSet<String> = BTreeSet::new();
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_secs_f64();
    for Profile { name, folder } in profiles {
        let main = key(folder, 0);
        let name = if stock(name) && !names.contains("personal") { "Personal".to_string() } else { name.clone() };
        let one = |what: &str| if profiles.len() > 1 { format!("{what} of the profile {name}") } else { what.to_string() };
        let state = firefox::session(folder).unwrap_or_else(|| {
            if firefox::has_session(folder) {
                found.left.push(Left::new("other", one("Open tabs"), "Valerie couldn't read the file that Firefox keeps them in"));
            }
            Value::Null
        });
        let mut boxes = boxes(folder);
        let taken = |n: &str, names: &BTreeSet<String>| names.contains(&n.to_lowercase());
        names.insert(name.to_lowercase());
        for b in boxes.values_mut() {
            if taken(&b.name, &names) {
                b.name = if b.name.eq_ignore_ascii_case(&name) { format!("{} (Container)", b.name) } else { format!("{} ({name})", b.name) };
            }
        }

        let (windows, older) = windows(&state);
        if older {
            found.notes.push(format!("Firefox has no page open{}, so its tabs from the time before came over.", if profiles.len() > 1 { format!(" in the profile {name}") } else { String::new() }));
        }
        let session = arrange(&windows, folder, &boxes);
        hidden |= session.groups.values().any(|g| g.title == HIDDEN);
        let mut r = Reader::new("firefox", &main);
        let (spaces, count) = r.windows(&session);
        together = together.max(windows.iter().filter(|w| !small(w)).count());

        // Containers with a tab, and those that someone is signed in to.
        let signed_in: BTreeSet<u32> = firefox::cookies(folder, now).map(|c| c.into_iter().filter(|c| !c.1.is_empty()).map(|c| c.0).collect()).unwrap_or_default();
        found.profiles.push((main.clone(), name.clone()));
        let mut idle = Vec::new();
        for (id, b) in &boxes {
            let k = key(folder, *id);
            let open = spaces.iter().any(|s| s.profile == k);
            if open || signed_in.contains(id) {
                names.insert(b.name.to_lowercase());
                found.within.insert(k.clone(), main.clone());
                found.profiles.push((k, b.name.clone()));
                contained = true;
                if !open {
                    idle.push(b.name.clone());
                }
            }
        }
        if !idle.is_empty() {
            found.notes.push(format!("No tab was open in {}, so there's no space for {}. {} in Valerie as {}, and a new space can use {}.", list(&idle), it(&idle, "it", "them"), it(&idle, "Its sign-ins are", "Their sign-ins are"), it(&idle, "a profile", "profiles"), it(&idle, "it", "them")));
        }
        found.spaces.extend(spaces);
        found.raw = Count { tabs: found.raw.tabs + count.tabs, folders: found.raw.folders + count.folders, splits: found.raw.splits + count.splits, spaces: found.spaces.len() };

        let mut marks = firefox::bookmarks(folder).unwrap_or_else(|e| {
            found.left.push(Left::new("other", one("Bookmarks"), format!("Valerie couldn't read them: {e:#}")));
            Vec::new()
        });
        let shut = r.left_tabs();
        marks.extend(put_away(&state, &windows, &main, &mut r));
        found.raw.tabs += r.left_tabs() - shut;
        found.bookmarks.push((main.clone(), marks));
        found.left.append(&mut r.left);
        found.left.extend(firefox::tags(folder));
        match firefox::history(folder) {
            Ok(pages) => found.history.push((main.clone(), pages)),
            Err(e) => found.left.push(Left::new("other", one("History"), format!("Valerie couldn't read it: {e:#}"))),
        }
        for e in firefox::extensions(folder) {
            if !found.left.contains(&e) {
                found.left.push(e);
            }
        }
    }
    if together > 1 {
        found.notes.push("The tabs of your Firefox windows are together, window by window.".into());
    }
    if contained {
        found.notes.push("Tabs in a container are in a space with its name, so its sign-ins stay apart. Firefox's containers share their passwords: the other spaces offer them under “Other spaces”.".into());
    }
    if hidden {
        found.notes.push(format!("Tabs that an extension had hidden are in folders called {HIDDEN}."));
    }
    for o in old {
        found.left.push(Left::new("other", format!("The Firefox profile {o}"), "Nobody opened it for more than a year"));
    }
    Ok(found)
}

pub fn it<'a>(all: &[String], one: &'a str, more: &'a str) -> &'a str {
    if all.len() == 1 { one } else { more }
}

pub fn list(all: &[String]) -> String {
    match all {
        [] => String::new(),
        [one] => format!("the container {one}"),
        [first @ .., last] => format!("the containers {} and {last}", first.join(", ")),
    }
}

/// A name that Firefox gave a profile by itself.
fn stock(name: &str) -> bool {
    ["", "default", "default-release", "default-esr", "default-beta", "default-nightly", "default-default", "dev-edition-default", "default user", "original profile"].contains(&name.trim().to_lowercase().as_str())
}

// ---------------------------------------------------------------- containers

struct Box {
    name: String,
    icon: String,
    color: String,
}

/// The person's containers by number. Those that an extension makes for a single tab aren't worth a space.
fn boxes(profile: &Path) -> BTreeMap<u32, Box> {
    let looks = firefox::container_looks(profile);
    let all = firefox::containers(profile).into_iter().filter(|c| !passing(&c.1));
    all.map(|(id, name)| {
        let (icon, color) = looks.get(&id).cloned().unwrap_or_default();
        (id, Box { name, icon, color })
    })
    .collect()
}

/// Whether an extension named it, which makes one for a single tab.
pub fn passing(name: &str) -> bool {
    name.strip_prefix("tmp").is_some_and(|r| !r.is_empty() && r.bytes().all(|b| b.is_ascii_digit()))
}

fn icon(name: &str) -> Option<String> {
    let sign = match name {
        "fingerprint" => "👤",
        "dollar" => "💵",
        "vacation" => "🏖",
        "food" => "🍴",
        "fruit" => "🍎",
        "pet" => "🐾",
        "chill" => "🕶",
        "fence" => "🚧",
        _ => return symbol(name),
    };
    Some(sign.into())
}

fn color(name: &str) -> Option<Rgb> {
    let c: [u8; 3] = match name {
        "blue" => [0x37, 0xad, 0xff],
        "turquoise" => [0x00, 0xc7, 0x9a],
        "green" => [0x51, 0xcd, 0x00],
        "yellow" => [0xff, 0xcb, 0x00],
        "orange" => [0xff, 0x9f, 0x00],
        "red" => [0xff, 0x61, 0x3d],
        "pink" => [0xff, 0x4b, 0xda],
        "purple" => [0xaf, 0x51, 0xf5],
        _ => return None,
    };
    Some(c.map(|x| x as f64 / 255.0))
}

// ---------------------------------------------------------------- windows

const HIDDEN: &str = "Hidden Tabs";

fn items<'a>(v: &'a Value, key: &str) -> Vec<&'a Value> {
    v[key].as_array().into_iter().flatten().filter(|x| x.is_object()).collect()
}

fn text(v: &Value, key: &str) -> String {
    v[key].as_str().unwrap_or_default().trim().to_string()
}

/// A pop-up or a web app.
fn small(w: &Value) -> bool {
    w["isPopup"] == true || w["isTaskbarTab"] == true
}

/// The page that a tab shows (its list of pages counts from 1), or the one that it was still loading.
fn page(t: &Value) -> (Page, String, String) {
    let all = items(t, "entries");
    let at = (t["index"].as_u64().unwrap_or(1).max(1) as usize - 1).min(all.len().saturating_sub(1));
    let (mut url, title) = all.get(at).map(|p| (text(p, "url"), text(p, "title"))).unwrap_or_default();
    let typed = text(t, "userTypedValue");
    if all.is_empty() && t["userTypedClear"].as_u64().unwrap_or(0) > 0 && typed.starts_with("http") {
        url = typed;
    }
    (firefox::page(&url, "firefox"), url, title)
}

fn has_page(w: &Value) -> bool {
    items(w, "tabs").iter().any(|t| matches!(page(t).0, Page::Real(_)))
}

/// The windows of a saved state. The page that Firefox shows after a crash holds the windows that it couldn't open again.
fn of_state(state: &Value, depth: usize) -> Vec<&Value> {
    let mut out = Vec::new();
    for w in items(state, "windows").into_iter().filter(|w| w["isPrivate"] != true) {
        out.push(w);
        for t in items(w, "tabs").into_iter().filter(|_| depth < 3) {
            if ["about:sessionrestore", "about:welcomeback"].contains(&page(t).1.as_str()) {
                out.extend(of_state(&t["formdata"]["id"]["sessionData"], depth + 1));
            }
        }
    }
    out
}

/// The open windows. With no page in any of them: those from the time before, or the one that was closed last.
fn windows(state: &Value) -> (Vec<&Value>, bool) {
    let open = of_state(state, 0);
    if open.iter().any(|w| has_page(w)) {
        return (open, false);
    }
    let last = &state["lastSessionState"];
    let before = of_state(last, 0);
    let closed = items(state, "_closedWindows").into_iter().filter(|w| !small(w) && w["isPrivate"] != true && has_page(w)).max_by_key(|w| w["closedAt"].as_u64().unwrap_or(0));
    let ended = last["session"]["lastUpdate"].as_u64().unwrap_or(0);
    match closed {
        Some(w) if w["closedAt"].as_u64().unwrap_or(0) > ended || !before.iter().any(|w| has_page(w)) => (vec![w], true),
        _ if before.iter().any(|w| has_page(w)) => (before, true),
        _ => (open, false),
    }
}

/// The windows in the form that Chrome's are read in: one for each container in each window.
fn arrange(windows: &[&Value], profile: &Path, boxes: &BTreeMap<u32, Box>) -> Session {
    let mut s = Session::default();
    let mut tokens: HashMap<String, Token> = HashMap::new();
    let mut token = |of: String| {
        let n = tokens.len() as u64 + 1;
        *tokens.entry(of).or_insert((n, 0))
    };
    let mut saved: HashSet<String> = HashSet::new();
    let mut splits: HashSet<Token> = HashSet::new();
    for (n, w) in windows.iter().enumerate() {
        let about: HashMap<String, &Value> = items(w, "groups").into_iter().map(|g| (text(g, "id"), g)).collect();
        let mut parts: BTreeMap<u32, (Vec<Tab>, Vec<Tab>)> = BTreeMap::new();
        for t in items(w, "tabs") {
            let of = t["userContextId"].as_u64().and_then(|c| u32::try_from(c).ok()).filter(|c| boxes.contains_key(c) && !small(w)).unwrap_or(0);
            let (page, url, title) = page(t);
            let shown = match page {
                Page::Real(u) => u,
                Page::Blank => "about:blank".into(),
                Page::No(_) => url,
            };
            let mut tab = Tab::new(shown, title, t["pinned"] == true);
            let group = text(t, "groupId");
            let part = parts.entry(of).or_default();
            if !group.is_empty() {
                let id = token(format!("group:{group}:{of}"));
                s.groups.entry(id).or_insert_with(|| {
                    let g = about.get(&group).copied().unwrap_or(&Value::Null);
                    // The part of a group that's in another container is a folder of its own.
                    let own = if saved.insert(group.clone()) { group.clone() } else { format!("{group}:{of}") };
                    Group { title: text(g, "name"), color: color_number(&text(g, "color")), saved: own }
                });
                tab.group = Some(id);
            } else if t["hidden"] == true && !tab.pinned {
                let id = token(format!("hidden:{n}:{of}"));
                s.groups.entry(id).or_insert_with(|| Group { title: HIDDEN.into(), ..Default::default() });
                tab.group = Some(id);
                part.1.push(tab);
                continue;
            }
            if let Some(split) = t["splitViewId"].as_i64() {
                tab.split = Some(token(format!("split:{n}:{split}:{of}")));
            }
            part.0.push(tab);
        }
        for (of, (mut tabs, hidden)) in parts {
            tabs.extend(hidden);
            // Half of a split isn't one.
            for i in 0..tabs.len() {
                let one = tabs[i].split;
                if one.is_some() && tabs.iter().filter(|t| t.split == one).count() < 2 {
                    tabs[i].split = None;
                }
                splits.extend(tabs[i].split);
            }
            let own = boxes.get(&of).map(|b| Own { id: format!("container:{}", key(profile, of)), name: b.name.clone(), icon: icon(&b.icon), profile: Some(key(profile, of)), theme: color(&b.color).and_then(|c| colors(&[c], None, None)) });
            s.windows.push(Window { kind: i32::from(small(w)), own, tabs, ..Default::default() });
        }
    }
    // Counted from the file, not from what was read above.
    let all = windows.iter().map(|w| w["tabs"].as_array().map_or(0, Vec::len)).sum();
    s.raw = (all, s.groups.len(), splits.len());
    s
}

/// The place of a color in Chrome's list of them.
fn color_number(name: &str) -> u32 {
    match name {
        "gray" | "grey" => 0,
        "blue" => 1,
        "red" => 2,
        "yellow" => 3,
        "green" => 4,
        "pink" => 5,
        "purple" => 6,
        "cyan" => 7,
        "orange" => 8,
        _ => u32::MAX,
    }
}

/// Saved groups that aren't open, and the tabs from before Firefox was last started, as folders among the bookmarks.
fn put_away(state: &Value, windows: &[&Value], main: &str, r: &mut Reader) -> Vec<Item> {
    let open: HashSet<String> = windows.iter().flat_map(|w| items(w, "tabs")).map(|t| text(t, "groupId")).collect();
    let one = |r: &mut Reader, t: &Value| match page(t) {
        (Page::Real(url), _, title) => Some(Item::Tab { id: r.id(format!("tab:{url}")), url, title, name: None }),
        (Page::No(why), url, title) => {
            r.left.push(Left::new("tab", if title.is_empty() { url } else { title }, why));
            None
        }
        _ => None,
    };
    let mut groups = Vec::new();
    for g in items(state, "savedGroups").into_iter().filter(|g| !open.contains(&text(g, "id"))) {
        r.place = format!("group:{}", text(g, "id"));
        let children: Vec<Item> = items(g, "tabs").into_iter().filter_map(|t| one(r, &t["state"])).collect();
        if !children.is_empty() {
            groups.push((text(g, "id"), crate::moving_chrome::group_name(&text(g, "name"), color_number(&text(g, "color")) as usize), children));
        }
    }
    r.place = "last time".into();
    let mut before = Vec::new();
    let have: HashSet<String> = windows.iter().flat_map(|w| items(w, "tabs")).map(|t| page(t).1).collect();
    for t in of_state(&state["lastSessionState"], 0).into_iter().filter(|w| !small(w)).flat_map(|w| items(w, "tabs")) {
        // Its groups are among the saved ones already.
        if t["pinned"] != true && text(t, "groupId").is_empty() && !have.contains(&page(t).1) {
            before.extend(one(r, t));
        }
    }
    r.place.clear();
    let mut folder = |what: &str, name: &str, children: Vec<Item>| (!children.is_empty()).then(|| Item::Folder { id: r.id(what.into()), name: name.into(), children });
    let closed = groups.into_iter().map(|(id, name, children)| Item::Folder { id: format!("{main}:group:{id}"), name, children }).collect();
    [folder("closed groups", "Closed Groups", closed), folder("last time", "Tabs From Last Time", before)].into_iter().flatten().collect()
}

#[cfg(test)]
#[path = "moving_firefox_tabs_tests.rs"]
mod tests;
