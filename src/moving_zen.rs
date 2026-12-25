//! Reads Zen's sidebar (zen-sessions.jsonlz4) into the common form of moving.rs. The rest is Firefox's (moving_firefox.rs).
//!
//! The file has one list of all tabs in the order of the sidebar. A tab names its space and the innermost group around it; a
//! group is a folder, a split or a plain group of open tabs. Folders hold a blank tab that only marks their place. Sign-ins
//! belong to Firefox's containers, and a space names the one it opens tabs in, so each container is a profile here.
use crate::config::Theme;
use crate::moving::{Count, Found, FoundSpace, Item, Left};
use crate::moving_arc::{colors, symbol, Rgb};
use crate::moving_firefox_tabs::{it, list as containers, passing};
use crate::moving_firefox::{self as firefox, Page};
use anyhow::{bail, Context, Result};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::path::{Path, PathBuf};

/// The profile that Zen opens, and the names of the others.
pub fn folder() -> Option<(PathBuf, Vec<String>)> {
    let root = match crate::moving::test_folder("zen") {
        Some(p) => p,
        None => dirs::home_dir()?.join("Library/Application Support/zen"),
    };
    let mut all = firefox::profiles(&root).into_iter();
    let first = all.next()?.1;
    Some((first, all.map(|p| p.0).collect()))
}

pub fn read(profile: &Path, others: &[String]) -> Result<Found> {
    let windows = firefox::session(profile).unwrap_or_default();
    let file = sidebar_file(profile, &windows)?;
    let (mut found, main) = sidebar(&file, &windows, profile)?;
    signed_in(&mut found, profile, &main);
    let marks = firefox::bookmarks(profile).unwrap_or_else(|e| {
        found.left.push(Left::new("other", "Bookmarks", format!("Valerie couldn't read them: {e:#}")));
        Vec::new()
    });
    found.bookmarks.push((main, marks));
    match firefox::history(profile) {
        // All containers share it.
        Ok(pages) => found.history.push((String::new(), pages)),
        Err(e) => found.left.push(Left::new("other", "History", format!("Valerie couldn't read it: {e:#}"))),
    }
    found.left.extend(firefox::extensions(profile));
    found.left.extend(firefox::tags(profile));
    let has = |file: &str, key: &str| firefox::json(&profile.join(file)).is_ok_and(|v| if key.is_empty() { &v } else { &v[key] }.as_object().map(|o| o.len()).or(v[key].as_array().map(Vec::len)).unwrap_or(0) > 0);
    if has("zen-boosts.jsonlz4", "") {
        found.left.push(Left::new("boost", "Your Zen Boosts", "Boosts only work in Zen. Valerie has boosts of its own, so they can be made again"));
    }
    if has("zen-space-routing.jsonlz4", "routes") {
        found.left.push(Left::new("other", "Your rules for which site opens in which space", "They stayed in Zen. The routes setting in Valerie does the same"));
    }
    // The file from a clean end is gone while it runs.
    if !profile.join("sessionstore.jsonlz4").is_file() {
        found.notes.push("Zen saves its sidebar every few minutes while it's open. If a tab from just now is missing, quit Zen and import again.".into());
    }
    for o in others {
        found.left.push(Left::new("other", format!("The Zen profile {o}"), "Valerie brings the profile that Zen opens"));
    }
    Ok(found)
}

/// Containers that no space or tab uses, but that someone is signed in with: each is a profile without a space.
fn signed_in(found: &mut Found, profile: &Path, main: &str) {
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_secs_f64();
    let names: BTreeMap<u32, String> = firefox::containers(profile).into_iter().filter(|c| !passing(&c.1)).collect();
    let mut idle = Vec::new();
    for (id, _) in firefox::cookies(profile, now).unwrap_or_default().into_iter().filter(|c| !c.1.is_empty()) {
        let (key, name) = (id.to_string(), if id == 0 { Some("Outside Containers".to_string()) } else { names.get(&id).cloned() });
        let Some(name) = name.filter(|_| !found.profiles.iter().any(|p| p.0 == key)) else { continue };
        found.within.insert(key.clone(), main.to_string());
        found.profiles.push((key, name.clone()));
        if id > 0 {
            idle.push(name);
        }
    }
    if !idle.is_empty() {
        found.notes.push(format!("No space uses {}. {} in Valerie as {}, and a new space can use {}.", containers(&idle), it(&idle, "Its sign-ins are", "Their sign-ins are"), it(&idle, "a profile", "profiles"), it(&idle, "it", "them")));
    }
}

/// The container whose profile gets what all of them share.
pub fn main_profile(profile: &Path) -> String {
    let windows = firefox::session(profile).unwrap_or_default();
    sidebar_file(profile, &windows).and_then(|f| sidebar(&f, &windows, profile)).map(|f| f.1).unwrap_or_else(|_| "0".into())
}

fn list<'a>(v: &'a Value, key: &str) -> Vec<&'a Value> {
    v[key].as_array().into_iter().flatten().filter(|x| x.is_object()).collect()
}

fn text(v: &Value, key: &str) -> String {
    v[key].as_str().unwrap_or_default().trim().to_string()
}

/// Its sidebar, or Zen's own newest copy of it when that can't be read, in the order in which Zen tries them.
fn sidebar_file(profile: &Path, windows: &Value) -> Result<Value> {
    // With several windows that each have their own sidebar, only the windows' file has them.
    if firefox::pref(profile, "zen.window-sync.enabled") == Some(json!(false)) {
        let mut all = json!({});
        for w in list(windows, "windows").into_iter().filter(|w| w["isPrivate"] != json!(true)) {
            for key in ["spaces", "tabs", "folders", "groups", "splitViewData"] {
                let id = ["uuid", "zenSyncId", "id", "id", "groupId"][["spaces", "tabs", "folders", "groups", "splitViewData"].iter().position(|k| *k == key).unwrap_or(0)];
                let have: HashSet<String> = list(&all, key).iter().map(|x| text(x, id)).filter(|x| !x.is_empty()).collect();
                let new: Vec<Value> = list(w, key).into_iter().filter(|x| !have.contains(&text(x, id))).cloned().collect();
                let mut both: Vec<Value> = list(&all, key).into_iter().cloned().collect();
                both.extend(new);
                all[key] = both.into();
            }
        }
        if !list(&all, "spaces").is_empty() {
            return Ok(all);
        }
    }
    let copies = profile.join("zen-sessions-backup");
    let mut dated: Vec<PathBuf> = std::fs::read_dir(&copies).into_iter().flatten().flatten().map(|e| e.path()).filter(|p| p.file_name().is_some_and(|n| n.to_string_lossy().starts_with("zen-sessions-"))).collect();
    dated.sort();
    dated.reverse();
    let first = profile.join("zen-sessions.jsonlz4");
    let files: Vec<PathBuf> = [first.clone(), copies.join("clean.jsonlz4"), copies.join("recovery.baklz4")].into_iter().chain(dated).filter(|p| p.is_file()).collect();
    if files.is_empty() {
        bail!("This Zen is older than 1.18. Update Zen, open it once, and import again");
    }
    let mut why = None;
    for f in &files {
        match firefox::json(f) {
            // Without spaces it's a broken file, not an empty browser.
            Ok(v) if !list(&v, "spaces").is_empty() => {
                if *f != first {
                    crate::log::line("import", format!("zen: used its own copy {}", f.file_name().unwrap_or_default().to_string_lossy()));
                }
                return Ok(v);
            }
            Ok(_) => why = why.or(Some(anyhow::anyhow!("it has no spaces in it"))),
            Err(e) => why = why.or(Some(e)),
        }
    }
    Err(why.unwrap_or_else(|| anyhow::anyhow!("it's missing"))).context("Valerie couldn't read Zen's sidebar")
}

#[derive(Clone, Copy, PartialEq)]
enum Kind {
    Folder,
    Split,
}

struct Group {
    kind: Kind,
    name: String,
    parent: Option<String>,
    space: String,
    /// A folder of Zen's, which is always pinned; not a plain group of open tabs.
    folder: bool,
}

/// Folders, splits and plain groups. Each of Zen's three lists has some of them again.
fn groups(json: &Value) -> HashMap<String, Group> {
    let mut all: HashMap<String, Group> = HashMap::new();
    for f in list(json, "folders") {
        let split = f["splitViewGroup"] == json!(true);
        all.insert(text(f, "id"), Group { kind: if split { Kind::Split } else { Kind::Folder }, name: text(f, "name"), parent: Some(text(f, "parentId")).filter(|p| !p.is_empty()), space: text(f, "workspaceId"), folder: !split });
    }
    let splits = list(json, "splitViewData").into_iter().map(|s| (text(s, "groupId"), Kind::Split, String::new()));
    let plain = list(json, "groups").into_iter().map(|g| (text(g, "id"), if g["splitView"] == json!(true) { Kind::Split } else { Kind::Folder }, text(g, "name")));
    for (id, kind, name) in splits.chain(plain) {
        all.entry(id).or_insert(Group { kind, name, parent: None, space: String::new(), folder: false });
    }
    all.remove("");
    all
}

/// The groups around something, the outermost first.
fn chain(groups: &HashMap<String, Group>, id: &str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    let mut at = Some(id.to_string());
    while let Some(g) = at.filter(|g| groups.contains_key(g)) {
        if out.contains(&g) {
            // A loop: it stands by itself.
            return vec![id.into()];
        }
        at = groups[&g].parent.clone();
        out.push(g);
    }
    out.reverse();
    out
}

/// Where the parts of the sidebar go: a row of essentials by container, or a space's pinned or open tabs.
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
enum Place {
    Row(u32),
    Pinned(String),
    Open(String),
}

#[derive(Default)]
struct Tree {
    lists: BTreeMap<Place, Vec<Item>>,
    /// Where each outermost group was put when its first tab came by.
    placed: HashMap<String, Place>,
}

impl Tree {
    /// Puts `item` at the end of the innermost of these groups, which are made on the way; with none it only makes them.
    fn put(&mut self, groups: &HashMap<String, Group>, chain: &[String], place: Place, item: Option<Item>) {
        let place = chain.first().map(|g| self.placed.entry(g.clone()).or_insert(place.clone()).clone()).unwrap_or(place);
        let mut at = self.lists.entry(place).or_default();
        for g in chain {
            let i = at.iter().position(|i| matches!(i, Item::Folder { id, .. } | Item::Split { id, .. } if id == g)).unwrap_or_else(|| {
                let (id, name) = (g.clone(), groups[g].name.clone());
                at.push(match groups[g].kind {
                    Kind::Folder => Item::Folder { id, name: if name.is_empty() { if groups[g].folder { "Folder".into() } else { "Group".into() } } else { name }, children: Vec::new() },
                    Kind::Split => Item::Split { id, children: Vec::new() },
                });
                at.len() - 1
            });
            at = match &mut at[i] {
                Item::Folder { children, .. } | Item::Split { children, .. } => children,
                Item::Tab { .. } => unreachable!("only groups were looked for"),
            };
        }
        at.extend(item);
    }

    fn take(&mut self, place: Place) -> Vec<Item> {
        self.lists.remove(&place).unwrap_or_default()
    }
}

/// The page that a tab shows (its list of pages counts from 1).
fn current(t: &Value) -> (String, String) {
    let pages = list(t, "entries");
    let at = (t["index"].as_u64().unwrap_or(1).max(1) as usize - 1).min(pages.len().saturating_sub(1));
    pages.get(at).map(|p| (text(p, "url"), text(p, "title"))).unwrap_or_default()
}

/// A tab's address and title: the page a pinned one goes back to, or the one an open tab shows.
fn address(t: &Value, pinned: bool) -> (Page, String) {
    let (url, title) = current(t);
    let home = &t["_zenPinnedInitialState"]["entry"];
    if pinned {
        if let p @ Page::Real(_) = firefox::page(&text(home, "url"), "zen") {
            let own = text(home, "title");
            let same = text(home, "url") == url;
            return (p, if own.is_empty() || same { title } else { own });
        }
    }
    (firefox::page(&url, "zen"), title)
}

fn container(v: &Value, key: &str) -> u32 {
    v[key].as_u64().and_then(|n| u32::try_from(n).ok()).unwrap_or(0)
}

const LOST: &str = "Zen keeps it in its files but shows it in no space";

/// Everything in the sidebar, and the container whose profile gets the bookmarks and passwords.
fn sidebar(json: &Value, windows: &Value, profile: &Path) -> Result<(Found, String)> {
    let mut found = Found { browser: "zen".into(), ..Default::default() };
    let spaces = list(json, "spaces");
    let names: BTreeMap<u32, String> = firefox::containers(profile).into_iter().collect();
    // One that was deleted is none at all.
    let known = |id: u32| if names.contains_key(&id) { id } else { 0 };
    let of_space: HashMap<String, u32> = spaces.iter().map(|s| (text(s, "uuid"), known(container(s, "containerTabId")))).collect();
    let used: BTreeSet<u32> = of_space.values().copied().collect();
    let first = spaces.first().map(|s| text(s, "uuid")).unwrap_or_default();
    let active = firefox::pref(profile, "zen.workspaces.active").and_then(|v| v.as_str().map(str::to_string)).filter(|a| of_space.contains_key(a)).unwrap_or_else(|| first.clone());
    let main = if used.contains(&0) { 0 } else { of_space[&first] };
    // Otherwise every space shows all of them.
    let apart = firefox::pref(profile, "zen.workspaces.separate-essentials") != Some(json!(false));

    let mut tabs = list(json, "tabs");
    let known_tabs: HashSet<String> = tabs.iter().map(|t| text(t, "zenSyncId")).collect();
    // Blank windows aren't in the sidebar's file, nor are open tabs when the person chose to share only pinned ones.
    let only_pinned = firefox::pref(profile, "zen.window-sync.sync-only-pinned-tabs") == Some(json!(true));
    let mut from_windows = Vec::new();
    for w in list(windows, "windows").into_iter().filter(|w| w["isPrivate"] != json!(true)) {
        let blank = w["isZenUnsynced"] == json!(true);
        from_windows.extend(list(w, "tabs").into_iter().filter(|t| (blank || only_pinned && t["pinned"] != json!(true)) && (text(t, "zenSyncId").is_empty() || !known_tabs.contains(&text(t, "zenSyncId")))));
    }
    let (own, extra) = (tabs.len(), from_windows.len());
    tabs.extend(from_windows);

    let groups = groups(json);
    // A tab that was never opened may name no space. The folder around it does, or the tabs beside it (they go by space).
    let part = |t: &Value| (t["zenEssential"] == json!(true), t["pinned"] == json!(true));
    let named = |t: &Value| Some(text(t, "zenWorkspace")).filter(|s| !s.is_empty());
    let around_it = |i: usize| -> Option<String> {
        let up = chain(&groups, &text(tabs[i], "groupId"));
        let inside = |g: &String| tabs.iter().filter(|t| text(t, "groupId") == *g).find_map(|t| named(t));
        let beside = |at: &mut dyn Iterator<Item = usize>| at.filter(|j| part(tabs[*j]) == part(tabs[i])).find_map(|j| named(tabs[j]));
        up.iter().find_map(|g| Some(groups[g].space.clone()).filter(|s| of_space.contains_key(s)).or_else(|| inside(g))).or_else(|| beside(&mut (0..i).rev())).or_else(|| beside(&mut (i + 1..tabs.len())))
    };
    let of_tab: Vec<String> = (0..tabs.len()).map(|i| named(tabs[i]).or_else(|| around_it(i).filter(|_| i < own)).unwrap_or_else(|| active.clone())).collect();
    let (mut tree, mut seen, mut strangers, mut skipped) = (Tree::default(), HashSet::new(), BTreeMap::<u32, usize>::new(), 0);
    let mut live = BTreeSet::new();
    let mut nameless: HashMap<String, usize> = HashMap::new();
    for (t, space) in tabs.iter().zip(&of_tab) {
        let mut id = text(t, "zenSyncId");
        if id.is_empty() {
            // One that's the same when Zen is read again.
            id = format!("tab:{space}:{}", current(t).0);
            let n = nameless.entry(id.clone()).or_default();
            *n += 1;
            id = format!("{id}:{n}");
        }
        if !seen.insert(id.clone()) {
            continue;
        }
        let row = t["zenEssential"] == json!(true);
        let marks = t["zenIsEmpty"] == json!(true);
        let pinned = (row || t["pinned"] == json!(true)) && t["zenIsGlance"] != json!(true);
        let around = chain(&groups, &text(t, "groupId"));
        let mine = known(container(t, "userContextId"));
        let (page, title) = address(t, pinned);
        let name = Some(text(t, "zenStaticLabel")).filter(|n| !n.is_empty());
        let shown = [name.clone().unwrap_or_default(), title.clone(), current(t).0].into_iter().find(|s| !s.is_empty()).unwrap_or_default();
        if !row && !of_space.contains_key(space) || row && apart && !used.contains(&mine) {
            if !marks && matches!(page, Page::Real(_)) {
                found.left.push(Left::new("tab", shown, LOST));
            } else {
                skipped += usize::from(!marks);
            }
            continue;
        }
        let place = if row { Place::Row(if apart { mine } else { main }) } else if pinned { Place::Pinned(space.clone()) } else { Place::Open(space.clone()) };
        if marks {
            tree.put(&groups, &around, place, None);
            continue;
        }
        if !text(t, "zenLiveFolderItemId").is_empty() {
            live.extend(around.last().map(|g| groups[g].name.clone()));
        }
        match page {
            Page::Blank => {
                skipped += 1;
                tree.put(&groups, &around, place, None);
            }
            Page::No(why) => {
                found.left.push(Left::new("tab", shown, why));
                tree.put(&groups, &around, place, None);
            }
            Page::Real(url) => {
                let theirs = match &place {
                    Place::Row(c) => *c,
                    _ => of_space[space],
                };
                if mine != theirs {
                    *strangers.entry(mine).or_default() += 1;
                }
                tree.put(&groups, &around, place, Some(Item::Tab { id, url, title, name }));
            }
        }
    }
    // A folder without its marker is still one of the person's.
    for f in list(json, "folders").into_iter().filter(|f| f["splitViewGroup"] != json!(true)) {
        let around = chain(&groups, &text(f, "id"));
        let space = around.iter().rev().map(|g| groups[g].space.clone()).find(|s| of_space.contains_key(s)).unwrap_or_else(|| first.clone());
        if !around.is_empty() {
            tree.put(&groups, &around, Place::Pinned(space), None);
        }
    }

    let stock = |s: &str| if s.is_empty() { "Space".to_string() } else { s.to_string() };
    for s in &spaces {
        let id = text(s, "uuid");
        let icon = text(s, "icon");
        found.spaces.push(FoundSpace {
            name: stock(&text(s, "name")),
            profile: of_space[&id].to_string(),
            icon: match icon.strip_suffix(".svg").and_then(|i| i.rsplit('/').next()) {
                Some(picture) => symbol(picture),
                None => Some(icon).filter(|i| !i.is_empty() && !i.contains(':')),
            },
            theme: theme(&s["theme"]),
            pinned: tree.take(Place::Pinned(id.clone())),
            open: tree.take(Place::Open(id.clone())),
            id,
        });
        if s["locked"] == json!(true) {
            found.notes.push(format!("Zen asks for your password before it shows the space {}. Valerie doesn't, so anyone at this computer can see its tabs.", stock(&text(s, "name"))));
        }
    }
    for c in &used {
        let items = tree.take(Place::Row(*c));
        found.favorites.push((c.to_string(), items));
    }

    // Each container that a space or a tab uses is a profile, the main one first.
    let mut keys = vec![main];
    keys.extend(used.iter().copied().filter(|c| *c != main));
    keys.extend(strangers.keys().copied().filter(|c| !used.contains(c)));
    for c in &keys {
        let of_first = spaces.iter().find(|s| of_space[&text(s, "uuid")] == *c).map(|s| stock(&text(s, "name")));
        found.profiles.push((c.to_string(), names.get(c).cloned().or(of_first).unwrap_or_else(|| "Personal".into())));
    }
    for (c, n) in &strangers {
        let what = names.get(c).map_or_else(|| "outside any container".to_string(), |n| format!("in the container {n}"));
        let tabs = if *n == 1 { "1 tab was".to_string() } else { format!("{n} tabs were") };
        found.notes.push(format!("{tabs} {what}, not in the one of their space. Valerie opens them with the sign-ins of the space."));
    }
    if keys.len() > 1 {
        found.notes.push(format!("Zen's containers share their passwords. They're all in the profile {}, and the other spaces offer them under “Other spaces”.", found.profiles[0].1));
    }
    if !live.is_empty() {
        found.notes.push("Live folders came over with the tabs that were in them, but they don't fetch new ones.".into());
    }
    if extra > 0 && !only_pinned {
        found.notes.push("Tabs of blank windows are with the open tabs of the space you used last.".into());
    }
    found.raw = raw(json, extra);
    found.raw.tabs = found.raw.tabs.saturating_sub(skipped);
    Ok((found, main.to_string()))
}

/// The same counted another way: from the lists that Zen keeps of each kind.
fn raw(json: &Value, extra: usize) -> Count {
    let all: Vec<String> = list(json, "tabs").into_iter().filter(|t| t["zenIsEmpty"] != json!(true)).map(|t| text(t, "zenSyncId")).collect();
    let nameless = all.iter().filter(|id| id.is_empty()).count();
    let ids: HashSet<String> = all.into_iter().filter(|id| !id.is_empty()).collect();
    let folders: HashSet<String> = list(json, "folders").into_iter().filter(|f| f["splitViewGroup"] != json!(true)).map(|f| text(f, "id")).collect();
    let holds = |id: &str| list(json, "tabs").into_iter().filter(|t| text(t, "groupId") == id).count();
    let known: HashSet<String> = list(json, "folders").into_iter().map(|f| text(f, "id")).collect();
    let plain = list(json, "groups").into_iter().filter(|g| g["splitView"] != json!(true) && !known.contains(&text(g, "id")) && holds(&text(g, "id")) > 0).count();
    let splits = list(json, "splitViewData").into_iter().filter(|s| holds(&text(s, "groupId")) > 0).count();
    Count { tabs: ids.len() + nameless + extra, folders: folders.len() + plain, splits, spaces: list(json, "spaces").len() }
}

/// Zen's colors for a space; none when it has its default look.
fn theme(v: &Value) -> Option<Theme> {
    let one = |c: &Value| -> Option<Rgb> {
        if let Some(a) = c["c"].as_array() {
            let n: Vec<f64> = a.iter().filter_map(Value::as_f64).map(|x| (x / 255.0).clamp(0.0, 1.0)).collect();
            return n.first_chunk::<3>().copied();
        }
        let hex = c["c"].as_str()?.trim().strip_prefix('#')?;
        let byte = |i: usize| u8::from_str_radix(hex.get(i..i + 2)?, 16).ok().map(|x| x as f64 / 255.0);
        (hex.len() >= 6).then(|| Some([byte(0)?, byte(2)?, byte(4)?]))?
    };
    let mut all: Vec<&Value> = list(v, "gradientColors");
    all.sort_by_key(|c| c["isPrimary"] != json!(true));
    let base: Vec<Rgb> = all.into_iter().filter_map(one).collect();
    colors(&base, None, v["opacity"].as_f64())
}

#[cfg(test)]
#[path = "moving_zen_tests.rs"]
mod tests;
