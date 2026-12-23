use anyhow::{anyhow, bail, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

const SOURCES: [&str; 12] = [
    "arc", "ardia", "chrome", "helium", "brave", "edge", "vivaldi", "chromium", "dia", "safari", "firefox", "zen",
];
const MAX_DEPTH: usize = 64;
const ARC_SIDEBAR: &str = "Library/Application Support/Arc/StorableSidebar.json";
/// The release's folder, then a developer build's.
const ARDIA_SESSIONS: [&str; 2] = ["Library/Application Support/com.ardia.browser/session.json", "Library/Application Support/Ardia/session.json"];
const SAFARI_BOOKMARKS: &str = "Library/Safari/Bookmarks.plist";
const FIREFOX_PROFILES: &str = "Library/Application Support/Firefox/Profiles";
const ZEN_PROFILES: &str = "Library/Application Support/zen/Profiles";
const FIREFOX_QUERY: &str = "SELECT b.id AS id, b.parent AS parent, b.type AS kind, \
    b.title AS title, p.url AS url FROM moz_bookmarks b \
    LEFT JOIN moz_places p ON p.id = b.fk;";

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct ImportedTab {
    pub title: String,
    pub url: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub enum ImportedNode {
    Tab(ImportedTab),
    Folder {
        title: String,
        children: Vec<ImportedNode>,
    },
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct ImportedSpace {
    pub title: String,
    pub pinned: Vec<ImportedNode>,
    pub tabs: Vec<ImportedTab>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Bookmark {
    pub title: String,
    pub url: String,
    pub folder: Vec<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Imported {
    pub spaces: Vec<ImportedSpace>,
    pub favorites: Vec<ImportedNode>,
    pub bookmarks: Vec<Bookmark>,
    /// Pages visited there, newest first.
    #[serde(default)]
    pub history: Vec<Visited>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct Visited {
    pub url: String,
    pub title: String,
    pub visits: u32,
    /// Unix seconds.
    pub last: u64,
}

/// Sources whose data exists on this machine.
pub fn available() -> Vec<&'static str> {
    SOURCES.into_iter().filter(|s| locate(s).is_some()).collect()
}

pub fn import(source: &str) -> Result<Imported> {
    if !SOURCES.contains(&source) {
        bail!("unknown import source: {source}");
    }
    let path = locate(source).ok_or_else(|| anyhow!("no {source} data found"))?;
    let mut out = match source {
        "arc" => arc(&path),
        "ardia" => ardia(&path),
        "safari" => safari(&path),
        "firefox" | "zen" => firefox(&path),
        _ => chromium_profiles(&chromium_folder(source).unwrap_or_default()),
    }?;
    out.history = visited(source, &path);
    Ok(out)
}

/// Where a browser built on Chromium keeps its profiles.
fn chromium_folder(source: &str) -> Option<PathBuf> {
    let folder = match source {
        "arc" => "Arc/User Data",
        "helium" => "net.imput.helium",
        "chrome" => "Google/Chrome",
        "brave" => "BraveSoftware/Brave-Browser",
        "edge" => "Microsoft Edge",
        "vivaldi" => "Vivaldi",
        "chromium" => "Chromium",
        "dia" => "Dia/User Data",
        _ => return None,
    };
    Some(dirs::home_dir()?.join("Library/Application Support").join(folder))
}

/// Its profiles that have `file`: the name you gave each, and where the file is. The first profile comes first.
fn profiles_with(folder: &Path, file: &str) -> Vec<(String, PathBuf)> {
    let names = read_json(&folder.join("Local State")).unwrap_or_default();
    let mut found: Vec<(u32, String, PathBuf)> = fs::read_dir(folder)
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| {
            let dir = e.file_name().to_string_lossy().into_owned();
            let nth = if dir == "Default" { 0 } else { dir.strip_prefix("Profile ")?.parse().ok()? };
            let name = names["profile"]["info_cache"][&dir]["name"].as_str().filter(|n| !n.trim().is_empty()).map(str::to_string);
            Some((nth, name.unwrap_or(dir), e.path().join(file)))
        })
        .filter(|(_, _, p)| p.is_file())
        .collect();
    found.sort();
    found.into_iter().map(|(_, name, path)| (name, path)).collect()
}

/// Every profile's bookmarks; with more than one profile, each in a folder with its name.
fn chromium_profiles(folder: &Path) -> Result<Imported> {
    let profiles = profiles_with(folder, "Bookmarks");
    let mut out = Imported::default();
    for (name, path) in &profiles {
        let mut from = chromium(path)?;
        if profiles.len() > 1 {
            from.bookmarks.iter_mut().for_each(|b| b.folder.insert(0, name.clone()));
        }
        out.bookmarks.append(&mut from.bookmarks);
    }
    Ok(out)
}

/// Most pages of history taken from another browser.
const HISTORY: usize = 5000;

/// The pages visited in another browser, newest first. Without them the rest still comes over, so a failure is only logged.
fn visited(source: &str, path: &Path) -> Vec<Visited> {
    // Chromium counts microseconds from 1601, Firefox from 1970.
    const CHROMIUM: &str = "SELECT url, COALESCE(title, ''), visit_count, last_visit_time / 1000000 - 11644473600 FROM urls \
        WHERE hidden = 0 AND url LIKE 'http%' ORDER BY last_visit_time DESC LIMIT 5000";
    const FIREFOX: &str = "SELECT url, COALESCE(title, ''), visit_count, last_visit_date / 1000000 FROM moz_places \
        WHERE hidden = 0 AND visit_count > 0 AND url LIKE 'http%' ORDER BY last_visit_date DESC LIMIT 5000";
    let (files, query) = match source {
        "firefox" | "zen" => (vec![path.to_path_buf()], FIREFOX),
        _ => (chromium_folder(source).map(|f| profiles_with(&f, "History")).unwrap_or_default().into_iter().map(|(_, p)| p).collect(), CHROMIUM),
    };
    let mut out: Vec<Visited> = Vec::new();
    for f in files {
        match pages_in(&f, query) {
            Ok(mut pages) => out.append(&mut pages),
            Err(e) => crate::log::line("import", format!("couldn't read the history in {}: {e:#}", f.display())),
        }
    }
    out.sort_by(|a, b| b.last.cmp(&a.last));
    out.truncate(HISTORY);
    out
}

fn pages_in(db: &Path, query: &str) -> Result<Vec<Visited>> {
    use rusqlite::{Connection, OpenFlags};
    let mut address = url::Url::from_file_path(db).map_err(|()| anyhow!("not a full path"))?;
    // The browser may be running and hold its lock; read the file as it is.
    address.set_query(Some("immutable=1"));
    let db = Connection::open_with_flags(address.as_str(), OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_URI)?;
    let mut rows = db.prepare(query)?;
    let pages = rows.query_map([], |r| {
        Ok(Visited { url: r.get(0)?, title: r.get(1)?, visits: r.get::<_, i64>(2)?.clamp(1, 1_000_000) as u32, last: r.get::<_, i64>(3)?.max(0) as u64 })
    })?;
    // A row that can't be read (the browser wrote to it just then) is left out.
    Ok(pages.flatten().collect())
}

/// The browsers on this computer Valerie can import from.
pub fn found() -> Vec<&'static str> {
    SOURCES.iter().copied().filter(|s| locate(s).is_some()).collect()
}

fn locate(source: &str) -> Option<PathBuf> {
    let home = dirs::home_dir()?;
    let path = match source {
        "arc" => home.join(ARC_SIDEBAR),
        "ardia" => return ARDIA_SESSIONS.iter().map(|p| home.join(p)).find(|p| p.is_file()),
        "safari" => home.join(SAFARI_BOOKMARKS),
        "firefox" => return firefox_places(&home.join(FIREFOX_PROFILES)),
        "zen" => return firefox_places(&home.join(ZEN_PROFILES)),
        _ => return profiles_with(&chromium_folder(source)?, "Bookmarks").into_iter().next().map(|(_, p)| p),
    };
    path.is_file().then_some(path)
}

fn firefox_places(profiles: &Path) -> Option<PathBuf> {
    let mut found: Vec<PathBuf> = fs::read_dir(profiles)
        .ok()?
        .filter_map(|e| e.ok())
        .map(|e| e.path().join("places.sqlite"))
        .filter(|p| p.is_file())
        .collect();
    found.sort();
    let chosen = found
        .iter()
        .find(|p| p.to_string_lossy().contains("default-release"))
        .or_else(|| found.first())
        .cloned();
    chosen
}

fn read_json(path: &Path) -> Result<Value> {
    let text = fs::read_to_string(path)?;
    Ok(serde_json::from_str(&text)?)
}

fn str_field(v: &Value, key: &str) -> String {
    v.get(key).and_then(Value::as_str).unwrap_or_default().to_owned()
}

fn non_empty(s: String) -> Option<String> {
    (!s.is_empty()).then_some(s)
}

/// Splits a Swift-encoded flat array of alternating keys and values.
fn flat_pairs(v: Option<&Value>) -> Vec<(&str, &Value)> {
    v.and_then(Value::as_array)
        .map(|a| {
            a.chunks(2)
                .filter_map(|c| match c {
                    [k, o] => Some((k.as_str()?, o)),
                    _ => None,
                })
                .collect()
        })
        .unwrap_or_default()
}

fn arc(path: &Path) -> Result<Imported> {
    let root = read_json(path).context("reading Arc sidebar")?;
    let containers = root
        .pointer("/sidebar/containers")
        .and_then(Value::as_array)
        .ok_or_else(|| anyhow!("Arc sidebar has no containers"))?;
    let c = containers
        .iter()
        .find(|c| c.get("spaces").is_some())
        .ok_or_else(|| anyhow!("Arc sidebar has no space container"))?;

    let mut w = Walker {
        items: flat_pairs(c.get("items")).into_iter().collect(),
        seen: HashSet::new(),
    };
    let mut out = Imported::default();

    for id in c
        .get("topAppsContainerIDs")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
    {
        out.favorites.extend(w.expand(id, 0));
    }

    for (_, space) in flat_pairs(c.get("spaces")) {
        let mut pinned_roots = Vec::new();
        let mut unpinned_roots = Vec::new();
        let mut section: Option<bool> = None;
        for tok in space
            .get("containerIDs")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
        {
            match tok {
                "pinned" => section = Some(true),
                "unpinned" => section = Some(false),
                id => match section {
                    Some(true) => pinned_roots.push(id),
                    Some(false) => unpinned_roots.push(id),
                    None => {}
                },
            }
        }

        let mut pinned = Vec::new();
        for id in pinned_roots {
            pinned.extend(w.expand(id, 0));
        }
        let mut unpinned = Vec::new();
        for id in unpinned_roots {
            unpinned.extend(w.expand(id, 0));
        }
        let mut tabs = Vec::new();
        flatten_tabs(&unpinned, &mut tabs);

        out.spaces.push(ImportedSpace {
            title: str_field(space, "title"),
            pinned,
            tabs,
        });
    }
    Ok(out)
}

/// Ardia's profiles as spaces: its tiles become favorites, its pinned tabs and folders stay pinned, the rest are open tabs.
fn ardia(path: &Path) -> Result<Imported> {
    let root = read_json(path).context("reading Ardia's session")?;
    let list = |key: &str| root.get(key).and_then(Value::as_array).map(Vec::as_slice).unwrap_or_default();
    let id_of = |v: &Value, key: &str| v.get(key).and_then(Value::as_str).map(str::to_owned);
    // In the order the sidebar shows them.
    let mut order: Vec<String> = Vec::new();
    for w in list("windows") {
        order.extend(w.get("tabIds").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_str).map(str::to_owned));
    }
    let mut rows: Vec<&Value> = list("tabs").iter().collect();
    rows.sort_by_key(|t| id_of(t, "id").and_then(|id| order.iter().position(|o| *o == id)).unwrap_or(usize::MAX));
    let tab = |t: &Value| {
        let pin = t.get("pin").filter(|p| !p.is_null());
        let url = pin.and_then(|_| non_empty(str_field(t, "pinnedUrl"))).unwrap_or_else(|| str_field(t, "url"));
        let title = non_empty(str_field(t, "customTitle")).unwrap_or_else(|| str_field(t, "title"));
        url.starts_with("http").then_some(ImportedTab { title, url })
    };
    let groups = list("groups");
    let in_group = |id: &str, g: &Value| g.get("tabIds").and_then(Value::as_array).is_some_and(|t| t.iter().any(|x| x.as_str() == Some(id)));
    // A folder lists the tabs of the folders inside it too; each tab goes in the innermost one.
    fn folder(g: &Value, groups: &[Value], rows: &[&Value], tab: &dyn Fn(&Value) -> Option<ImportedTab>, in_group: &dyn Fn(&str, &Value) -> bool, depth: usize) -> ImportedNode {
        let id = str_field(g, "id");
        let inner: Vec<&Value> = groups.iter().filter(|c| depth < MAX_DEPTH && !id.is_empty() && str_field(c, "parentId") == id).collect();
        let mut children: Vec<ImportedNode> = inner.iter().map(|c| folder(c, groups, rows, tab, in_group, depth + 1)).collect();
        children.extend(rows.iter().filter(|t| {
            let t = str_field(t, "id");
            in_group(&t, g) && !inner.iter().any(|c| in_group(&t, c))
        }).filter_map(|t| tab(t)).map(ImportedNode::Tab));
        ImportedNode::Folder { title: non_empty(str_field(g, "name")).unwrap_or_else(|| "Folder".into()), children }
    }
    let mut out = Imported::default();
    let profiles = root.get("profiles").and_then(Value::as_object).ok_or_else(|| anyhow!("Ardia's session has no profiles"))?;
    let mut ids: Vec<&str> = list("profileOrder").iter().filter_map(Value::as_str).filter(|p| profiles.contains_key(*p)).collect();
    ids.extend(profiles.keys().map(String::as_str).filter(|p| !list("profileOrder").iter().any(|o| o.as_str() == Some(p))));
    for p in ids {
        let here = |v: &Value| str_field(v, "profileId") == p;
        let folders: Vec<&Value> = groups.iter().filter(|g| here(g) && g.get("pinned").and_then(Value::as_bool) == Some(true)).collect();
        let mut space = ImportedSpace { title: str_field(&profiles[p], "name"), ..Default::default() };
        let known = |id: &str| folders.iter().any(|g| str_field(g, "id") == id);
        for g in folders.iter().filter(|g| !known(&str_field(g, "parentId"))) {
            space.pinned.push(folder(g, groups, &rows, &tab, &in_group, 0));
        }
        for t in rows.iter().filter(|t| here(t)) {
            let id = str_field(t, "id");
            let (Some(found), false) = (tab(t), folders.iter().any(|g| in_group(&id, g))) else { continue };
            match t.pointer("/pin/as").and_then(Value::as_str) {
                Some("tile") => out.favorites.push(ImportedNode::Tab(found)),
                Some(_) => space.pinned.push(ImportedNode::Tab(found)),
                None => space.tabs.push(found),
            }
        }
        if !space.pinned.is_empty() || !space.tabs.is_empty() {
            out.spaces.push(space);
        }
    }
    Ok(out)
}

struct Walker<'a> {
    items: HashMap<&'a str, &'a Value>,
    seen: HashSet<&'a str>,
}

impl<'a> Walker<'a> {
    fn expand(&mut self, id: &'a str, depth: usize) -> Vec<ImportedNode> {
        if depth > MAX_DEPTH || !self.seen.insert(id) {
            return Vec::new();
        }
        let Some(&item) = self.items.get(id) else {
            return Vec::new();
        };
        let Some(data) = item.get("data") else {
            return Vec::new();
        };
        if let Some(tab) = data.get("tab") {
            let url = str_field(tab, "savedURL");
            if url.is_empty() {
                return Vec::new();
            }
            let title = non_empty(str_field(item, "title"))
                .unwrap_or_else(|| str_field(tab, "savedTitle"));
            return vec![ImportedNode::Tab(ImportedTab { title, url })];
        }
        if data.get("list").is_some() {
            let children = self.kids(item, depth);
            return vec![ImportedNode::Folder {
                title: str_field(item, "title"),
                children,
            }];
        }
        if data.get("splitView").is_some() || data.get("itemContainer").is_some() {
            return self.kids(item, depth);
        }
        Vec::new()
    }

    fn kids(&mut self, item: &'a Value, depth: usize) -> Vec<ImportedNode> {
        let mut out = Vec::new();
        for child in item
            .get("childrenIds")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
        {
            out.extend(self.expand(child, depth + 1));
        }
        out
    }
}

fn flatten_tabs(nodes: &[ImportedNode], out: &mut Vec<ImportedTab>) {
    for node in nodes {
        match node {
            ImportedNode::Tab(t) => out.push(t.clone()),
            ImportedNode::Folder { children, .. } => flatten_tabs(children, out),
        }
    }
}

fn chromium(path: &Path) -> Result<Imported> {
    let root = read_json(path).context("reading bookmarks file")?;
    let roots = root
        .get("roots")
        .and_then(Value::as_object)
        .ok_or_else(|| anyhow!("bookmarks file has no roots"))?;
    let mut out = Imported::default();
    for key in ["bookmark_bar", "other", "synced"] {
        if let Some(node) = roots.get(key) {
            chromium_walk(node, &mut Vec::new(), &mut out.bookmarks, 0);
        }
    }
    Ok(out)
}

fn chromium_walk(node: &Value, folder: &mut Vec<String>, out: &mut Vec<Bookmark>, depth: usize) {
    if depth > MAX_DEPTH {
        return;
    }
    match node.get("type").and_then(Value::as_str) {
        Some("url") => {
            let url = str_field(node, "url");
            if !url.is_empty() {
                out.push(Bookmark {
                    title: str_field(node, "name"),
                    url,
                    folder: folder.clone(),
                });
            }
        }
        Some("folder") => {
            let name = str_field(node, "name");
            let pushed = !name.is_empty();
            if pushed {
                folder.push(name);
            }
            for child in node.get("children").and_then(Value::as_array).into_iter().flatten() {
                chromium_walk(child, folder, out, depth + 1);
            }
            if pushed {
                folder.pop();
            }
        }
        _ => {}
    }
}

fn safari(path: &Path) -> Result<Imported> {
    let root: plist::Value = plist::from_file(path).context("reading Safari bookmarks")?;
    let mut out = Imported::default();
    safari_walk(&root, &mut Vec::new(), &mut out.bookmarks, 0);
    Ok(out)
}

fn safari_walk(node: &plist::Value, folder: &mut Vec<String>, out: &mut Vec<Bookmark>, depth: usize) {
    let Some(dict) = node.as_dictionary() else {
        return;
    };
    if depth > MAX_DEPTH {
        return;
    }
    let text = |key: &str| {
        dict.get(key)
            .and_then(plist::Value::as_string)
            .unwrap_or_default()
            .to_owned()
    };
    match dict.get("WebBookmarkType").and_then(plist::Value::as_string) {
        Some("WebBookmarkTypeLeaf") => {
            let url = text("URLString");
            let title = dict
                .get("URIDictionary")
                .and_then(plist::Value::as_dictionary)
                .and_then(|d| d.get("title"))
                .and_then(plist::Value::as_string)
                .unwrap_or_default()
                .to_owned();
            if !url.is_empty() {
                out.push(Bookmark {
                    title,
                    url,
                    folder: folder.clone(),
                });
            }
        }
        Some("WebBookmarkTypeList") => {
            let title = text("Title");
            let name = if title == "com.apple.ReadingList" {
                "Reading List".to_owned()
            } else {
                title
            };
            let pushed = !name.is_empty();
            if pushed {
                folder.push(name);
            }
            if let Some(children) = dict.get("Children").and_then(plist::Value::as_array) {
                for child in children {
                    safari_walk(child, folder, out, depth + 1);
                }
            }
            if pushed {
                folder.pop();
            }
        }
        _ => {}
    }
}

#[derive(Deserialize)]
struct PlacesRow {
    id: i64,
    parent: Option<i64>,
    kind: i64,
    title: Option<String>,
    url: Option<String>,
}

struct TempDir(PathBuf);

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn firefox(db: &Path) -> Result<Imported> {
    let rows = query_places_copy(db)?;
    let by_id: HashMap<i64, &PlacesRow> = rows.iter().map(|r| (r.id, r)).collect();
    let mut out = Imported::default();
    for row in rows.iter().filter(|r| r.kind == 1) {
        let Some(url) = row
            .url
            .as_deref()
            .filter(|u| !u.is_empty() && !u.starts_with("place:"))
        else {
            continue;
        };
        out.bookmarks.push(Bookmark {
            title: row.title.clone().unwrap_or_default(),
            url: url.to_owned(),
            folder: firefox_folder(row.parent, &by_id),
        });
    }
    Ok(out)
}

fn firefox_folder(mut id: Option<i64>, by_id: &HashMap<i64, &PlacesRow>) -> Vec<String> {
    let mut parts = Vec::new();
    for _ in 0..MAX_DEPTH {
        let Some(row) = id.and_then(|i| by_id.get(&i)) else {
            break;
        };
        if row.kind == 2 {
            if let Some(t) = row.title.as_deref().filter(|t| !t.is_empty()) {
                parts.push(t.to_owned());
            }
        }
        id = row.parent;
    }
    parts.reverse();
    parts
}

/// Copies places.sqlite (and its WAL) to a temp dir so Firefox's lock does not matter.
fn query_places_copy(db: &Path) -> Result<Vec<PlacesRow>> {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let dir = std::env::temp_dir().join(format!("valerie-import-{}-{nanos}", std::process::id()));
    let _guard = TempDir(dir.clone());
    fs::create_dir_all(&dir).context("creating temp dir")?;
    let copy = dir.join("places.sqlite");
    fs::copy(db, &copy).context("copying Firefox places database")?;
    let mut wal = db.as_os_str().to_owned();
    wal.push("-wal");
    let wal = PathBuf::from(wal);
    if wal.is_file() {
        fs::copy(&wal, dir.join("places.sqlite-wal")).context("copying Firefox WAL")?;
    }
    let output = crate::platform::command("/usr/bin/sqlite3")
        .arg("-json")
        .arg(&copy)
        .arg(FIREFOX_QUERY)
        .output()
        .context("running sqlite3")?;
    if !output.status.success() {
        bail!("sqlite3 failed reading Firefox database");
    }
    if output.stdout.iter().all(u8::is_ascii_whitespace) {
        return Ok(Vec::new());
    }
    serde_json::from_slice(&output.stdout).context("parsing sqlite3 output")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_chrome_profile_and_its_history_come_over() {
        let dir = std::env::temp_dir().join(format!("valerie-import-test-{}", std::process::id()));
        for (d, url) in [("Default", "https://a.com/"), ("Profile 2", "https://b.com/"), ("Guest Profile", "https://c.com/")] {
            std::fs::create_dir_all(dir.join(d)).unwrap();
            let b = serde_json::json!({ "roots": { "bookmark_bar": { "type": "folder", "name": "Bar", "children": [{ "type": "url", "name": "x", "url": url }] } } });
            std::fs::write(dir.join(d).join("Bookmarks"), b.to_string()).unwrap();
        }
        std::fs::write(dir.join("Local State"), r#"{"profile":{"info_cache":{"Profile 2":{"name":"Work"}}}}"#).unwrap();
        let got: Vec<_> = super::chromium_profiles(&dir).unwrap().bookmarks.into_iter().map(|b| (b.url, b.folder.join("/"))).collect();
        assert_eq!(got, [("https://a.com/".to_string(), "Default/Bar".to_string()), ("https://b.com/".into(), "Work/Bar".into())]);

        let db = dir.join("Default/His tory");
        let c = rusqlite::Connection::open(&db).unwrap();
        c.execute_batch("CREATE TABLE urls(url TEXT, title TEXT, visit_count INTEGER, last_visit_time INTEGER, hidden INTEGER);
            INSERT INTO urls VALUES('https://a.com/', 'A', 3, (11644473600 + 1700000000) * 1000000, 0), ('chrome://settings', 'S', 1, 1, 0), ('https://h.com/', 'H', 1, 1, 1);").unwrap();
        // Chrome is running: it holds its lock.
        c.execute_batch("BEGIN EXCLUSIVE").unwrap();
        let q = "SELECT url, title, visit_count, last_visit_time / 1000000 - 11644473600 FROM urls WHERE hidden = 0 AND url LIKE 'http%'";
        assert_eq!(super::pages_in(&db, q).unwrap(), [super::Visited { url: "https://a.com/".into(), title: "A".into(), visits: 3, last: 1_700_000_000 }]);
        drop(c);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn ardias_profiles_become_spaces() {
        let session = serde_json::json!({
            "profileOrder": ["b", "a", "gone"], "profiles": { "a": { "name": "Personal" }, "b": { "name": "Work" }, "c": { "name": "Empty" } },
            "windows": [{ "tabIds": ["5", "1", "2", "3", "4", "6", "7"] }],
            "groups": [
                { "id": "g", "name": "Docs", "pinned": true, "profileId": "a", "tabIds": ["2", "3"] },
                { "id": "h", "name": "", "parentId": "g", "pinned": true, "profileId": "a", "tabIds": ["3"] },
            ],
            "tabs": [
                { "id": "1", "profileId": "a", "url": "https://one.example/now", "pinnedUrl": "https://one.example/", "pin": { "as": "tile" }, "title": "One" },
                { "id": "2", "profileId": "a", "url": "https://two.example/", "pin": { "as": "row" }, "title": "Two", "customTitle": "Second" },
                { "id": "3", "profileId": "a", "url": "https://three.example/", "pin": null, "title": "Three" },
                { "id": "4", "profileId": "a", "url": "https://four.example/", "pin": null, "title": "Four" },
                { "id": "5", "profileId": "a", "url": "https://five.example/", "pin": null, "title": "Five" },
                { "id": "6", "profileId": "a", "url": "", "pin": null, "title": "" },
                { "id": "7", "profileId": "b", "url": "https://seven.example/", "pin": { "as": "row" }, "title": "Seven" },
            ],
        });
        let file = std::env::temp_dir().join(format!("valerie-ardia-{}.json", crate::crypt::hex(&crate::crypt::random::<6>())));
        fs::write(&file, session.to_string()).unwrap();
        let got = ardia(&file).unwrap();
        fs::remove_file(&file).unwrap();
        let show = |v: &Vec<ImportedNode>| serde_json::to_string(v).unwrap();
        assert_eq!(got.spaces.iter().map(|s| s.title.as_str()).collect::<Vec<_>>(), ["Work", "Personal"]);
        assert_eq!(show(&got.favorites), r#"[{"Tab":{"title":"One","url":"https://one.example/"}}]"#);
        assert_eq!(show(&got.spaces[1].pinned), r#"[{"Folder":{"title":"Docs","children":[{"Folder":{"title":"Folder","children":[{"Tab":{"title":"Three","url":"https://three.example/"}}]}},{"Tab":{"title":"Second","url":"https://two.example/"}}]}}]"#);
        assert_eq!(got.spaces[1].tabs.iter().map(|t| t.title.as_str()).collect::<Vec<_>>(), ["Five", "Four"]);
        assert!(got.spaces[0].tabs.is_empty() && got.spaces[0].pinned.len() == 1);
    }
}
