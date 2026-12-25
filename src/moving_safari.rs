//! Reads Safari into the common form of moving.rs. Its profiles, tab groups, pinned tabs and windows are all rows in
//! SafariTabs.db; bookmarks, history and cookies have files of their own. macOS shows these files only to apps with Full Disk
//! Access. The passwords are in the system's own store, so they come from the file that Safari or Passwords exports.
use crate::import::Visited;
use crate::moving::{Count, Found, FoundSpace, Item, Left};
use crate::moving_arc::{colors, symbol, Rgb};
use crate::moving_chromium::{copy_of, Password, Passwords};
use crate::moving_firefox::Page;
use crate::platform::Cookie;
use anyhow::{bail, Context, Result};
use plist::{Dictionary, Value};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};

pub const NO_ACCESS: &str = "Valerie needs Full Disk Access to read Safari's files";
const DEFAULT: &str = "DefaultProfile";
/// Dates count from 2001.
const EPOCH: f64 = 978_307_200.0;

/// The home folder that Safari's files are in.
pub fn home() -> Option<PathBuf> {
    crate::moving::test_folder("safari").or_else(dirs::home_dir)
}

fn library(home: &Path) -> PathBuf {
    home.join("Library/Safari")
}

/// Its sandbox.
fn inside(home: &Path) -> PathBuf {
    home.join("Library/Containers/com.apple.Safari/Data/Library")
}

pub fn bookmarks_file(home: &Path) -> PathBuf {
    library(home).join("Bookmarks.plist")
}

pub fn read(home: &Path) -> Result<Found> {
    // Only opening a file tells whether macOS allows it.
    if let Err(e) = std::fs::File::open(bookmarks_file(home)) {
        if e.kind() == std::io::ErrorKind::PermissionDenied {
            bail!("{NO_ACCESS}");
        }
    }
    let tabs = inside(home).join("Safari/SafariTabs.db");
    let older = library(home).join("SafariTabs.db");
    let db = if tabs.is_file() || !older.is_file() { tabs } else { older };
    let mut found = Found { browser: "safari".into(), ..Default::default() };
    let mut db = match std::fs::File::open(&db) {
        Ok(_) => Db::open(&db).unwrap_or_else(|e| {
            found.left.push(Left::new("other", "Open tabs, tab groups and pinned tabs", format!("Valerie couldn't read them: {e:#}")));
            Db::default()
        }),
        Err(e) if e.kind() == std::io::ErrorKind::PermissionDenied => bail!("{NO_ACCESS}"),
        Err(_) => Db::default(),
    };
    let profiles = db.profiles();
    found.profiles = profiles.iter().map(|p| (p.key.clone(), p.name.clone())).collect();
    let scoped = db.sidebar(&profiles, &mut found);
    bookmarks(home, &profiles, scoped, &mut found);
    for p in &profiles {
        match history(home, p) {
            Ok(pages) => found.history.push((p.key.clone(), pages)),
            Err(e) => found.left.push(Left::new("other", format!("History of the profile {}", p.name), format!("Valerie couldn't read it: {e:#}"))),
        }
    }
    found.left.extend(extensions(home));
    Ok(found)
}

// ---------------------------------------------------------------- the tabs

struct Profile {
    /// `external_uuid`, which its cookies go by.
    key: String,
    /// iCloud's id, which its history goes by in newer versions.
    server: String,
    name: String,
    icon: Option<String>,
    color: Option<Rgb>,
    favorites: Option<String>,
}

#[derive(Default)]
struct Row {
    id: i64,
    parent: i64,
    folder: bool,
    subtype: i64,
    special: i64,
    hidden: bool,
    gone: bool,
    title: String,
    url: String,
    uuid: String,
    server: String,
    extra: Dictionary,
    local: Dictionary,
}

struct Window {
    profile: i64,
    local: i64,
    private: i64,
    unnamed: Vec<i64>,
    open: bool,
}

#[derive(Default)]
struct Db {
    rows: Vec<Row>,
    at: HashMap<i64, usize>,
    windows: Vec<Window>,
    colors: HashMap<i64, Rgb>,
    /// No window had a page, so those from the time before are read as well.
    older: bool,
}

fn dict(blob: Option<Vec<u8>>) -> Dictionary {
    blob.and_then(|b| Value::from_reader(std::io::Cursor::new(b)).ok()).and_then(Value::into_dictionary).unwrap_or_default()
}

fn text(d: &Dictionary, key: &str) -> String {
    d.get(key).and_then(Value::as_string).unwrap_or_default().trim().to_string()
}

impl Db {
    fn open(path: &Path) -> Result<Self> {
        let (_copy, c) = copy_of(path)?;
        let mut db = Db::default();
        // Versions differ in their columns, so each is asked for by name and may be missing.
        let mut q = c.prepare("SELECT * FROM bookmarks ORDER BY parent, order_index, id")?;
        let mut rows = q.query([])?;
        while let Some(r) = rows.next()? {
            let n = |k: &str| r.get::<_, Option<i64>>(k).ok().flatten().unwrap_or(0);
            let t = |k: &str| r.get::<_, Option<String>>(k).ok().flatten().unwrap_or_default().trim().to_string();
            let b = |k: &str| dict(r.get::<_, Option<Vec<u8>>>(k).ok().flatten());
            let closed = r.get::<_, Option<f64>>("date_closed").ok().flatten().is_some_and(|d| d > 0.0);
            db.at.insert(n("id"), db.rows.len());
            db.rows.push(Row {
                id: n("id"),
                parent: n("parent"),
                folder: n("type") == 1,
                subtype: n("subtype"),
                special: n("special_id"),
                hidden: n("hidden") != 0,
                gone: n("deleted") != 0 || closed,
                title: t("title"),
                url: t("url"),
                uuid: t("external_uuid"),
                server: t("server_id"),
                extra: b("extra_attributes"),
                local: b("local_attributes"),
            });
        }
        let mut unnamed: HashMap<i64, Vec<i64>> = HashMap::new();
        if let Ok(mut q) = c.prepare("SELECT window_id, tab_group_id FROM windows_unnamed_tab_groups ORDER BY id") {
            for (w, g) in q.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?.filter_map(rusqlite::Result::ok) {
                unnamed.entry(w).or_default().push(g);
            }
        }
        let mut last = Vec::new();
        if let Ok(mut q) = c.prepare("SELECT * FROM windows ORDER BY id") {
            let mut rows = q.query([])?;
            while let Some(r) = rows.next()? {
                let n = |k: &str| r.get::<_, Option<i64>>(k).ok().flatten().unwrap_or(0);
                let about = dict(r.get::<_, Option<Vec<u8>>>("extra_attributes").ok().flatten());
                let private = about.get("IsPrivateWindow").and_then(Value::as_boolean) == Some(true);
                let closed = r.get::<_, Option<f64>>("date_closed").ok().flatten().is_some_and(|d| d > 0.0);
                last.push(n("is_last_session") == 1 && !private);
                db.windows.push(Window { profile: n("active_profile_id"), local: n("local_tab_group_id"), private: n("private_tab_group_id"), unnamed: unnamed.remove(&n("id")).unwrap_or_default(), open: !closed && !private });
            }
        }
        // Safari may close its windows as it quits, and show an empty one when it opens. Those of the last session are the ones
        // that it can open again.
        if !db.windows.iter().any(|w| w.open && db.has_page(w)) {
            let before: Vec<bool> = db.windows.iter().zip(last).map(|(w, last)| last && !w.open && db.has_page(w)).collect();
            db.older = before.contains(&true);
            db.windows.iter_mut().zip(before).for_each(|(w, before)| w.open |= before);
        }
        if let Ok(mut q) = c.prepare("SELECT parent, value FROM settings WHERE key = 'ProfileColor' AND deleted = 0") {
            for (of, v) in q.query_map([], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, Vec<u8>>(1)?)))?.filter_map(rusqlite::Result::ok) {
                db.colors.extend(color(&dict(Some(v))).map(|c| (of, c)));
            }
        }
        Ok(db)
    }

    fn has_page(&self, w: &Window) -> bool {
        self.rows.iter().any(|r| !r.folder && !r.gone && (r.parent == w.local && w.local != 0 || w.unnamed.contains(&r.parent)) && matches!(page(&shows(r)), Page::Real(_)))
    }

    fn row(&self, id: i64) -> Option<&Row> {
        self.at.get(&id).map(|i| &self.rows[*i])
    }

    /// The row and the folders that it's in, inside out.
    fn up(&self, id: i64) -> Vec<&Row> {
        let (mut out, mut next) = (Vec::new(), self.row(id));
        while let Some(r) = next.filter(|_| out.len() < 100) {
            out.push(r);
            next = (r.parent != r.id).then(|| self.row(r.parent)).flatten();
        }
        out
    }

    fn there(&self, id: i64) -> bool {
        self.up(id).iter().all(|r| !r.gone)
    }

    fn profiles(&self) -> Vec<Profile> {
        let mut out: Vec<Profile> = Vec::new();
        for r in self.rows.iter().filter(|r| r.folder && r.subtype == 2 && !r.gone) {
            let main = r.uuid == DEFAULT;
            let name = if !r.title.is_empty() { r.title.clone() } else if main { "Personal".into() } else { "Safari".into() };
            let icon = text(&r.extra, "SymbolImageName");
            let new = Profile { key: r.uuid.clone(), server: r.server.clone(), name, icon: sign(&icon), color: self.colors.get(&r.id).copied(), favorites: Some(text(&r.extra, "CustomFavoritesFolderServerID")).filter(|f| !f.is_empty()) };
            if main { out.insert(0, new) } else { out.push(new) }
        }
        // Before anybody makes a second one, there may be no row for it.
        if out.first().is_none_or(|p| p.key != DEFAULT) {
            out.insert(0, Profile { key: DEFAULT.into(), server: DEFAULT.into(), name: "Personal".into(), icon: None, color: None, favorites: None });
        }
        out
    }

    /// The spaces, and the favorites that tab groups have of their own.
    fn sidebar(&mut self, profiles: &[Profile], found: &mut Found) -> Vec<Item> {
        let known: HashMap<String, &str> = profiles.iter().map(|p| (p.key.to_lowercase(), p.key.as_str())).collect();
        let of = |id: i64| self.up(id).iter().find(|r| r.subtype == 2).and_then(|r| known.get(&r.uuid.to_lowercase()).copied());
        let mut spaces: Vec<FoundSpace> = profiles
            .iter()
            .map(|p| FoundSpace { id: format!("profile:{}", p.key), name: p.name.clone(), profile: p.key.clone(), icon: p.icon.clone(), theme: p.color.and_then(|c| colors(&[c], None, None)), ..Default::default() })
            .collect();
        let place = |key: &str| profiles.iter().position(|p| p.key == key).unwrap_or(0);
        let (mut tabs, mut links) = (Tabs::default(), Tabs::default());
        let inside = |folder: i64| self.rows.iter().filter(move |r| !r.folder && r.parent == folder && !r.gone);

        let mut scoped = Vec::new();
        let private: HashSet<i64> = self.windows.iter().map(|w| w.private).filter(|p| *p != 0).collect();
        let mut of_windows: HashSet<i64> = private.clone();
        of_windows.extend(self.windows.iter().flat_map(|w| w.unnamed.iter().copied().chain([w.local])).filter(|g| *g != 0));
        let is = |r: &Row, key: &str| r.extra.get(key).and_then(Value::as_boolean) == Some(true);
        // Pinned tabs first, then the tab groups.
        for r in self.rows.iter().filter(|r| r.folder && self.there(r.id)) {
            let Some(rest) = r.uuid.strip_prefix("pinned") else { continue };
            let key = match rest.strip_prefix('-') {
                Some(uuid) => known.get(&uuid.to_lowercase()).copied().or_else(|| of(r.id)).unwrap_or(DEFAULT),
                None if rest.is_empty() => DEFAULT,
                None => continue,
            };
            let items: Vec<Item> = inside(r.id).filter_map(|t| tabs.one(t, true, None)).collect();
            spaces[place(key)].pinned.extend(items);
        }
        let mut groups = 0;
        for r in self.rows.iter().filter(|r| r.folder && r.subtype == 0 && r.special == 0 && !r.hidden && r.id != 0 && r.uuid != "Root" && self.there(r.id)) {
            let own = r.uuid.starts_with("pinned") || ["privatePinned", "recentlyClosed"].contains(&r.uuid.as_str());
            if own || of_windows.contains(&r.id) || is(r, "IsUnnamed") || is(r, "com.apple.bookmarks.OmitFromUI") {
                continue;
            }
            let (first, then): (Vec<&Row>, Vec<&Row>) = inside(r.id).partition(|t| is(t, "IsPinned"));
            let children = first.into_iter().map(|t| (t, true)).chain(then.into_iter().map(|t| (t, false))).filter_map(|(t, pinned)| tabs.one(t, pinned, None)).collect();
            let name = if r.title.is_empty() { "Tab Group".into() } else { r.title.clone() };
            for f in self.rows.iter().filter(|f| f.folder && f.subtype == 1 && f.parent == r.id && self.there(f.id)) {
                let children: Vec<Item> = inside(f.id).filter_map(|t| links.one(t, false, None)).collect();
                if !children.is_empty() {
                    scoped.push(Item::Folder { id: format!("group favorites:{}", r.uuid), name: name.clone(), children });
                }
            }
            groups += 1;
            spaces[place(of(r.id).unwrap_or(DEFAULT))].pinned.push(Item::Folder { id: format!("group:{}", r.uuid), name, children });
        }
        let mut together = 0;
        for w in self.windows.iter().filter(|w| w.open) {
            let mut any = false;
            for g in w.unnamed.iter().copied().chain([w.local]).filter(|g| *g != 0 && !private.contains(g) && self.there(*g)) {
                let shown = of(w.profile);
                for t in inside(g) {
                    // The window's own folder isn't in a profile, so the tab or the window says which one it is.
                    let by = t.local.get("TabPageContextIDKey").and_then(Value::as_dictionary).map(|d| text(d, "profileIdentifier").to_lowercase());
                    let key = of(g).or_else(|| known.get(&by?).copied()).or(shown).unwrap_or(DEFAULT);
                    let items = tabs.one(t, false, Some(key));
                    any |= items.is_some();
                    spaces[place(key)].open.extend(items);
                }
            }
            together += usize::from(any);
        }

        // Counted the other way round: every tab, but for those that are known not to be the person's open ones.
        let aside = |r: &Row| {
            private.contains(&r.id) || ["privatePinned", "recentlyClosed"].contains(&r.uuid.as_str()) || [1, 5].contains(&r.subtype) || r.special != 0
        };
        // Tabs of other devices, and of windows that are closed.
        let elsewhere = |r: &Row| !tabs.used.contains(&r.id) && self.up(r.parent).iter().any(|f| f.subtype == 3 || f.subtype == 4 || of_windows.contains(&f.id));
        let all = self.rows.iter().filter(|r| !r.folder && self.there(r.id) && !self.up(r.parent).iter().any(|f| aside(f)) && !elsewhere(r)).count();
        found.raw = Count { tabs: all.saturating_sub(tabs.blank), folders: groups, splits: 0, spaces: spaces.len() };
        if groups > 0 {
            found.notes.push("Tab groups are folders at the end of the pinned tabs.".into());
        }
        if together > 1 {
            found.notes.push("The tabs of your Safari windows are together, window by window.".into());
        }
        if self.older {
            found.notes.push("Safari had no page open, so the tabs from the time before came over.".into());
        }
        found.left.append(&mut tabs.left);
        // Not open tabs, so they don't count as such.
        found.left.extend(links.left.into_iter().map(|l| Left { kind: "other".into(), ..l }));
        found.spaces = spaces;
        scoped
    }
}

/// What a tab becomes.
#[derive(Default)]
struct Tabs {
    used: HashSet<i64>,
    blank: usize,
    left: Vec<Left>,
    seen: HashMap<String, usize>,
}

impl Tabs {
    /// `window`: the profile, for a tab that is in a window and not in a group.
    fn one(&mut self, t: &Row, pinned: bool, window: Option<&str>) -> Option<Item> {
        if !self.used.insert(t.id) {
            return None;
        }
        let first = |all: [String; 3]| all.into_iter().find(|s| !s.is_empty()).unwrap_or_default();
        let shows = shows(t);
        let title = first([t.title.clone(), text(&t.extra, "LocalTitle"), String::new()]);
        // A pinned tab goes back to the page that was pinned.
        let (url, title) = if pinned {
            (first([text(&t.extra, "PinnedAddress"), text(&t.local, "PinnedPageURL"), shows]), first([text(&t.extra, "PinnedTitle"), text(&t.local, "PinnedPageTitle"), title]))
        } else {
            (shows, title)
        };
        match page(&url) {
            // Safari may number the tabs of its windows anew, so those go by their address.
            Page::Real(url) => {
                let id = if window.is_some() || t.uuid.is_empty() {
                    let what = format!("{}:tab:{url}", window.unwrap_or("group"));
                    let n = self.seen.entry(what.clone()).or_default();
                    *n += 1;
                    format!("{what}:{n}")
                } else {
                    format!("tab:{}", t.uuid)
                };
                Some(Item::Tab { id, url, title, name: None })
            }
            Page::Blank => {
                self.blank += 1;
                None
            }
            Page::No(why) => {
                self.left.push(Left::new("tab", if title.is_empty() { url } else { title }, why));
                None
            }
        }
    }
}

/// The address of the page that a tab shows.
fn shows(t: &Row) -> String {
    [t.url.clone(), text(&t.extra, "LocalURL"), current(&t.local).unwrap_or_default()].into_iter().find(|s| !s.is_empty()).unwrap_or_default()
}

fn page(url: &str) -> Page {
    match url.split(':').next().unwrap_or_default().to_ascii_lowercase().as_str() {
        "favorites" | "topsites" => Page::Blank,
        "bookmarks" | "history" | "safari-resource" | "safari" => Page::No("It's one of Safari's own pages".into()),
        "safari-web-extension" | "safari-extension" => Page::No("It's a page of an extension in Safari".into()),
        _ => crate::moving_firefox::page(url, "safari"),
    }
}

/// The page that a tab shows, from its back and forward list.
fn current(local: &Dictionary) -> Option<String> {
    let state = local.get("SessionState")?.as_data()?;
    let state = dict(Some(state.get(4..)?.to_vec()));
    let past = state.get("SessionHistory")?.as_dictionary()?;
    let all = past.get("SessionHistoryEntries")?.as_array()?;
    let at = past.get("SessionHistoryCurrentIndex").and_then(Value::as_unsigned_integer).map_or(all.len().checked_sub(1)?, |n| n as usize);
    Some(text(all.get(at)?.as_dictionary()?, "SessionHistoryEntryURL"))
}

/// A color that Safari keeps in the form of an archived object.
fn color(d: &Dictionary) -> Option<Rgb> {
    let real = |o: &Dictionary, k: &str| o.get(k).and_then(|v| v.as_real().or_else(|| v.as_signed_integer().map(|n| n as f64))).filter(|n| (0.0..=1.0).contains(n));
    d.get("$objects")?.as_array()?.iter().filter_map(Value::as_dictionary).find_map(|o| Some([real(o, "redComponent")?, real(o, "greenComponent")?, real(o, "blueComponent")?]))
}

fn sign(name: &str) -> Option<String> {
    let sign = match name.split('.').next().unwrap_or_default() {
        "shippingbox" => "📦",
        "tram" => "🚋",
        "snowflake" => "❄",
        "wrench" => "🔧",
        "scissors" => "✂",
        "curlybraces" => "⌨",
        "lightbulb" => "💡",
        "staroflife" => "⚕",
        "guitars" => "🎸",
        "paintpalette" => "🎨",
        "globe" => "🌍",
        "bicycle" => "🚲",
        "sunrise" | "sunset" => "🌅",
        "graduationcap" => "🎓",
        "" => return None,
        first => return symbol(first),
    };
    Some(sign.into())
}

// ---------------------------------------------------------------- bookmarks, history, extensions

fn bookmarks(home: &Path, profiles: &[Profile], scoped: Vec<Item>, found: &mut Found) {
    let file = bookmarks_file(home);
    let root = if file.is_file() { Value::from_file(&file).map_err(anyhow::Error::from) } else { Ok(Value::Dictionary(Dictionary::new())) };
    let mut all: BTreeMap<&str, Vec<Item>> = BTreeMap::new();
    match root {
        Ok(root) => {
            let mut m = Marks { seen: HashMap::new(), theirs: profiles.iter().filter_map(|p| Some((p.favorites.clone()?, p.key.as_str()))).collect(), all: BTreeMap::new() };
            let top = root.as_dictionary().and_then(|d| d.get("Children")).and_then(Value::as_array).cloned().unwrap_or_default();
            let mut out = Vec::new();
            let kind = |v: &Value| v.as_dictionary().map(|d| text(d, "Title")).unwrap_or_default();
            // What's on the bookmarks bar comes first, as it is; the others stay in a folder with their name.
            for v in top.iter().filter(|v| kind(v) == "BookmarksBar").chain(top.iter().filter(|v| kind(v) != "BookmarksBar")) {
                match (kind(v).as_str(), m.item(v, 0)) {
                    ("BookmarksBar", Some(Item::Folder { children, .. })) => out.extend(children),
                    ("BookmarksMenu", Some(Item::Folder { id, children, .. })) if !children.is_empty() => out.push(Item::Folder { id, name: "Bookmarks Menu".into(), children }),
                    ("com.apple.ReadingList", Some(Item::Folder { id, children, .. })) if !children.is_empty() => out.push(Item::Folder { id, name: "Reading List".into(), children }),
                    ("BookmarksMenu" | "com.apple.ReadingList", _) => {}
                    (_, i) => out.extend(i),
                }
            }
            all = m.all;
            all.entry(DEFAULT).or_default().splice(0..0, out);
        }
        Err(e) => found.left.push(Left::new("other", "Bookmarks", format!("Valerie couldn't read them: {e:#}"))),
    }
    if !scoped.is_empty() {
        all.entry(DEFAULT).or_default().push(Item::Folder { id: "group favorites".into(), name: "Favorites of Tab Groups".into(), children: scoped });
    }
    found.bookmarks = all.into_iter().filter(|b| !b.1.is_empty()).map(|(k, items)| (k.to_string(), items)).collect();
}

/// The same bookmarks with ids of one profile, because several can have the same folder.
fn of_profile(items: &[Item], key: &str) -> Vec<Item> {
    let mut out = items.to_vec();
    for i in &mut out {
        match i {
            Item::Tab { id, .. } => *id = format!("{key}:{id}"),
            Item::Folder { id, children, .. } | Item::Split { id, children } => {
                *id = format!("{key}:{id}");
                *children = of_profile(children, key);
            }
        }
    }
    out
}

struct Marks<'a> {
    seen: HashMap<String, usize>,
    /// Folders that are the favorites of one profile: they go there.
    theirs: Vec<(String, &'a str)>,
    all: BTreeMap<&'a str, Vec<Item>>,
}

impl Marks<'_> {
    fn item(&mut self, v: &Value, depth: usize) -> Option<Item> {
        let d = v.as_dictionary().filter(|_| depth < 200)?;
        let uuid = text(d, "WebBookmarkUUID");
        // The same id can be in the file twice.
        let n = self.seen.entry(uuid.clone()).or_default();
        *n += 1;
        let id = format!("bookmark:{uuid}:{n}");
        match text(d, "WebBookmarkType").as_str() {
            "WebBookmarkTypeLeaf" => {
                let inner = |k: &str, t: &str| d.get(k).and_then(Value::as_dictionary).map(|d| text(d, t)).unwrap_or_default();
                let name = [inner("URIDictionary", "title"), text(d, "Title"), inner("ReadingListNonSync", "Title")].into_iter().find(|t| !t.is_empty()).unwrap_or_default();
                let url = text(d, "URLString");
                (!url.is_empty()).then(|| Item::Tab { id, url, title: name.clone(), name: (!name.is_empty()).then_some(name) })
            }
            "WebBookmarkTypeList" => {
                let children: Vec<Item> = d.get("Children").and_then(Value::as_array).into_iter().flatten().filter_map(|c| self.item(c, depth + 1)).collect();
                let server = d.get("Sync").and_then(Value::as_dictionary).map(|s| text(s, "ServerID")).unwrap_or_default();
                let name = text(d, "Title");
                let of: Vec<&str> = self.theirs.iter().filter(|(f, _)| *f == server || *f == uuid).map(|t| t.1).collect();
                // Safari's own folders are everybody's.
                if !of.is_empty() && !of.contains(&DEFAULT) && !["BookmarksBar", "BookmarksMenu", "com.apple.ReadingList"].contains(&name.as_str()) {
                    for key in of {
                        self.all.entry(key).or_default().extend(of_profile(&children, key));
                    }
                    return None;
                }
                Some(Item::Folder { id, name: if name.is_empty() { "Folder".into() } else { name }, children })
            }
            _ => None,
        }
    }
}

fn history(home: &Path, p: &Profile) -> Result<Vec<Visited>> {
    let mut files = Vec::new();
    if p.key == DEFAULT {
        files.push(library(home).join("History.db"));
    } else {
        // Newer versions name the folder by the other id, and may have left the older one.
        let all = inside(home).join("Safari/Profiles");
        let here: Vec<PathBuf> = std::fs::read_dir(&all).into_iter().flatten().flatten().map(|e| e.path()).collect();
        let named = |id: &str| here.iter().find(|f| !id.is_empty() && f.file_name().is_some_and(|n| n.to_string_lossy().eq_ignore_ascii_case(id))).cloned();
        files.extend([named(&p.server), named(&p.key)].into_iter().flatten().map(|f| f.join("History.db")));
        files.dedup();
    }
    let mut out: HashMap<String, Visited> = HashMap::new();
    for db in files.iter().filter(|f| f.is_file()) {
        let (_copy, c) = copy_of(db)?;
        // Pages that only sent the browser on to another one don't count.
        let mut q = c.prepare("SELECT i.url, i.visit_count, COALESCE(v.title, ''), v.visit_time FROM history_visits v JOIN history_items i ON i.id = v.history_item WHERE i.url LIKE 'http%' AND v.load_successful = 1 AND v.redirect_destination IS NULL ORDER BY v.visit_time")?;
        let mut rows = q.query([])?;
        while let Some(r) = rows.next()? {
            let (url, title, at): (String, String, f64) = (r.get(0)?, r.get(2)?, r.get(3)?);
            let v = out.entry(url.clone()).or_insert_with(|| Visited { url, title: String::new(), visits: 1, last: 0 });
            v.visits = v.visits.max(r.get::<_, i64>(1)?.clamp(1, 1_000_000) as u32);
            let last = (at + EPOCH).max(0.0) as u64;
            if !title.is_empty() && last >= v.last {
                v.title = title;
            }
            v.last = v.last.max(last);
        }
    }
    let mut out: Vec<Visited> = out.into_values().collect();
    out.sort_by(|a, b| b.last.cmp(&a.last).then_with(|| a.url.cmp(&b.url)));
    Ok(out)
}

/// Extensions that are on. Each is part of an app.
fn extensions(home: &Path) -> Vec<Left> {
    let apps: Vec<(String, String)> = crate::extensions::in_apps()
        .into_iter()
        .filter_map(|a| Some((Value::from_file(a.appex.join("Contents/Info.plist")).ok()?.as_dictionary().map(|d| text(d, "CFBundleIdentifier"))?, a.app)))
        .collect();
    let mut out = Vec::new();
    for kind in ["WebExtensions", "AppExtensions"] {
        let all = Value::from_file(inside(home).join(format!("Safari/{kind}/Extensions.plist"))).ok().and_then(Value::into_dictionary).unwrap_or_default();
        for (key, _) in all.iter().filter(|(_, v)| v.as_dictionary().and_then(|d| d.get("Enabled")).and_then(Value::as_boolean) == Some(true)) {
            let id = key.split(" (").next().unwrap_or(key);
            out.push(match apps.iter().find(|a| a.0 == id) {
                Some((_, app)) => Left::new("extension", app.clone(), "It's part of an app on this computer, and Valerie can use it from there: search for the app's name on the Extensions page"),
                None => Left::new("extension", id, "It works in Safari only"),
            });
        }
    }
    out
}

// ---------------------------------------------------------------- sign-ins and passwords

/// The cookies of a profile that are still good.
pub fn cookies(home: &Path, profile: &str, now: f64) -> Result<Vec<Cookie>> {
    const NAME: &str = "Cookies.binarycookies";
    let file = if profile == DEFAULT {
        // The sandbox may only have a link to the older folder.
        [inside(home).join("Cookies").join(NAME), home.join("Library/Cookies").join(NAME)].into_iter().find(|f| f.exists())
    } else {
        let all = inside(home).join("WebKit/WebsiteDataStore");
        std::fs::read_dir(all).into_iter().flatten().flatten().find(|e| e.file_name().to_string_lossy().eq_ignore_ascii_case(profile)).map(|e| e.path().join("Cookies").join(NAME)).filter(|f| f.exists())
    };
    let Some(file) = file else { return Ok(Vec::new()) };
    let data = std::fs::read(file)?;
    if !data.starts_with(b"cook") {
        bail!("the file isn't in a form that Valerie knows");
    }
    let all = crate::platform::binary_cookies(&data);
    // Older files don't say anything about other sites' requests.
    let says = all.iter().any(|c| c.1 & 0x18 != 0);
    Ok(all
        .into_iter()
        .filter(|(c, _, apart)| !apart && c.expires > now)
        .map(|(mut c, flags, _)| {
            c.same_site = match flags & 0x18 {
                0x00 if says => "none",
                0x08 => "lax",
                0x18 => "strict",
                _ => "",
            }
            .into();
            c
        })
        .collect())
}

/// The passwords in the file that Safari or the Passwords app exports.
pub fn exported(file: &Path) -> Result<Passwords> {
    let bytes = std::fs::read(file).context("Valerie couldn't open the file")?;
    let rows = crate::passwords::parse_csv(String::from_utf8_lossy(&bytes).trim_start_matches('\u{feff}'));
    let names: Vec<String> = rows.first().map(|r| r.iter().map(|n| n.trim().to_lowercase()).collect()).unwrap_or_default();
    let at = |all: &[&str]| names.iter().position(|n| all.contains(&n.as_str()));
    let (Some(url), Some(user), Some(pass)) = (at(&["url", "website"]), at(&["username", "user name"]), at(&["password"])) else {
        bail!("it isn't a file of exported passwords");
    };
    let (notes, codes) = (at(&["notes"]), at(&["otpauth"]));
    let mut out = Passwords::default();
    let (mut with_notes, mut with_codes) = (0, 0);
    for r in rows.iter().skip(1) {
        let get = |i: usize| r.get(i).cloned().unwrap_or_default();
        let (address, password) = (get(url), get(pass));
        if r.len() < 2 || address.is_empty() && password.is_empty() {
            continue;
        }
        out.rows += 1;
        let whole = if address.contains("://") { address.clone() } else { format!("https://{address}") };
        let origin = url::Url::parse(&whole).ok().filter(|u| u.host_str().is_some() && u.scheme().starts_with("http")).map(|u| u.origin().ascii_serialization());
        let Some(origin) = origin else {
            out.left.push(Left::new("login", "One without a site", "It has no site's address"));
            continue;
        };
        let site = crate::filters::host_of(&origin).to_string();
        if password.is_empty() {
            out.left.push(Left::new("login", site, "Its password is empty"));
            continue;
        }
        with_notes += usize::from(notes.is_some_and(|i| !get(i).is_empty()));
        with_codes += usize::from(codes.is_some_and(|i| !get(i).is_empty()));
        out.add(Password { origin, username: get(user), password, modified: 0 }, site);
    }
    for (n, what, why) in [(with_notes, "note", "Valerie has no notes on passwords. They're still in the Passwords app"), (with_codes, "verification code", "They're still in the Passwords app")] {
        if n > 0 {
            out.left.push(Left::new("other", if n == 1 { format!("1 {what} on a password") } else { format!("{n} {what}s on passwords") }, why));
        }
    }
    Ok(out)
}

#[cfg(test)]
#[path = "moving_safari_tests.rs"]
mod tests;
