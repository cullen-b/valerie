//! Reads Dia's sidebar into the common form of moving.rs.
//!
//! Each of Dia's profiles has a `tabs.db`, an SQLite database that SQLCipher locks with a key made from "Dia Safe Storage" (the
//! key to its passwords too). It's opened in memory, so nothing that was unlocked is ever written to the disk. In it, `nodes`
//! is a tree: favorites, pinned tabs and windows at the top, then folders, tabs, and the panes of each tab.
use crate::config::Theme;
use crate::moving::{Count, Found, FoundSpace, Item, Left};
use crate::moving_arc::{colors, Rgb};
use crate::moving_chromium::{self as chromium, cc, Key};
use anyhow::{bail, Context, Result};
use rusqlite::{types::Value, Connection};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};

pub fn folder() -> Option<PathBuf> {
    if let Some(p) = crate::moving::test_folder("dia") {
        return Some(p);
    }
    Some(dirs::home_dir()?.join("Library/Application Support/Dia"))
}

pub fn user_data(root: &Path) -> PathBuf {
    root.join("User Data")
}

pub fn read(root: &Path, key: &Key) -> Result<Found> {
    let data = user_data(root);
    let folders = chromium::profile_folders(&data);
    if !folders.iter().any(|p| data.join(p).join(TABS).is_file()) {
        bail!("this Dia keeps its tabs the way old versions did. Update Dia, open it once, and import again");
    }
    let names = chromium::profile_names(&data);
    let mut found = Found { browser: "dia".into(), ..Default::default() };
    let mut closed: Vec<(String, Vec<Item>)> = Vec::new();
    let mut why = None;
    let mut some = false;
    for p in &folders {
        let has = |f: &str| data.join(p).join(f).is_file();
        // A profile without tabs can still have bookmarks and logins.
        if !has(TABS) && !["Login Data", "Bookmarks", "EncryptedBookmarks2"].iter().any(|f| has(f)) {
            continue;
        }
        let from = found.spaces.len();
        if has(TABS) {
            match open(&data.join(p).join(TABS), key, &format!("profile/{p}/tabs")).and_then(|c| sidebar(&c, p, &mut found)) {
                Ok(groups) => {
                    some = true;
                    closed.extend((!groups.is_empty()).then(|| (p.clone(), groups)));
                }
                Err(e) => {
                    let name = names.get(p).unwrap_or(p);
                    found.left.push(Left::new("other", format!("Tabs of the profile {name}"), format!("Valerie couldn't read them: {e:#}")));
                    why = Some(e);
                }
            }
        }
        let named = names.get(p).filter(|n| !chromium::is_stock_name(n)).cloned();
        let space = found.spaces[from..].iter().find(|s| !s.name.is_empty()).map(|s| s.name.clone());
        found.profiles.push((p.clone(), named.or(space).unwrap_or_else(|| "Personal".into())));
    }
    if let Some(e) = why.filter(|_| !some) {
        return Err(e.context("Valerie couldn't read its tabs"));
    }
    chromium::fill(&mut found, &data, Some(key));
    if !closed.is_empty() {
        found.notes.push("Tab groups that you had closed in Dia are in the folder Closed Groups, in Dia Bookmarks.".into());
    }
    for (p, groups) in closed {
        if let Some((_, marks)) = found.bookmarks.iter_mut().find(|b| b.0 == p) {
            marks.push(Item::Folder { id: format!("closed:{p}"), name: "Closed Groups".into(), children: groups });
        }
    }
    let rules = open(&data.join("external_link_rules.db"), key, "global/external_link_rules").and_then(|c| rows(&c, "external_link_destination_rules"));
    if rules.is_ok_and(|r| !r.is_empty()) {
        found.left.push(Left::new("other", "Your rules for which site opens in which space", "They stayed in Dia. The routes setting in Valerie does the same"));
    }
    Ok(found)
}

// ---------------------------------------------------------------- the locked database

const TABS: &str = "tabs.db";
const PAGE: usize = 4096;
/// Each page ends with what it was locked with (16 bytes) and its fingerprint (64).
const LOCKED: usize = PAGE - 80;
/// Every copy of Dia makes the keys of its databases with this.
const DIA: [u8; 32] = [
    0x88, 0xe7, 0xb5, 0x51, 0xef, 0xd7, 0xb6, 0x89, 0xdb, 0x89, 0xe1, 0x3f, 0xe6, 0x6d, 0x67, 0x02, 0x07, 0xb0, 0xbd, 0x64, 0x25, 0x78, 0xf1, 0xd1, 0x70, 0xa9, 0xe8, 0x53, 0x5d, 0x04, 0xc8, 0xe3,
];

/// The key of one database. `label` says which one it is, with the name of the profile's folder in it.
fn key_of(key: &Key, label: &str) -> [u8; 32] {
    let salt = cc::hmac_sha256(&DIA, label.as_bytes());
    let first = cc::hmac_sha256(&salt, key.raw());
    cc::hmac_sha256(&first, &[label.as_bytes(), &[1]].concat())
}

fn be(b: &[u8]) -> u32 {
    u32::from_be_bytes([b[0], b[1], b[2], b[3]])
}

/// What Dia wrote last is only in the file beside the database. The pages of its finished changes, and how many pages there are.
fn newest(wal: &[u8]) -> (HashMap<u32, &[u8]>, Option<u32>) {
    let (mut pages, mut size) = (HashMap::new(), None);
    if wal.len() < 32 || be(wal) & !1 != 0x377f_0682 || be(&wal[8..]) as usize != PAGE {
        return (pages, size);
    }
    let big = be(wal) & 1 == 1;
    let word = |b: &[u8]| if big { be(b) } else { u32::from_le_bytes([b[0], b[1], b[2], b[3]]) };
    let sum = |b: &[u8], (mut x, mut y): (u32, u32)| {
        for c in b.chunks_exact(8) {
            x = x.wrapping_add(word(c)).wrapping_add(y);
            y = y.wrapping_add(word(&c[4..])).wrapping_add(x);
        }
        (x, y)
    };
    let mut at = sum(&wal[..24], (0, 0));
    if at != (be(&wal[24..]), be(&wal[28..])) {
        return (pages, size);
    }
    let mut unfinished = Vec::new();
    for f in wal[32..].chunks_exact(24 + PAGE) {
        at = sum(&f[24..], sum(&f[..8], at));
        // The rest is from before the file was started over, or not wholly written.
        if f[8..16] != wal[16..24] || at != (be(&f[16..]), be(&f[20..])) {
            break;
        }
        unfinished.push((be(f), &f[24..]));
        if be(&f[4..]) > 0 {
            pages.extend(unfinished.drain(..));
            size = Some(be(&f[4..]));
        }
    }
    (pages, size)
}

/// The database as SQLite knows it. Every page's fingerprint has to be right.
fn unlock(main: &[u8], wal: &[u8], key: &[u8; 32]) -> Result<Vec<u8>> {
    let (newer, size) = newest(wal);
    let count = size.unwrap_or((main.len() / PAGE) as u32);
    let page = |n: u32| newer.get(&n).copied().or_else(|| main.get((n as usize - 1) * PAGE..n as usize * PAGE));
    let first = page(1).filter(|_| count > 0).context("it's empty")?;
    let salt: Vec<u8> = first[..16].iter().map(|b| b ^ 0x3a).collect();
    let prints = cc::pbkdf2_sha512(key, &salt, 2).context("the key can't be made")?;
    let mut out = Vec::with_capacity(count as usize * PAGE);
    for n in 1..=count {
        let p = page(n).with_context(|| format!("page {n} is missing"))?;
        let from = if n == 1 { 16 } else { 0 };
        if cc::hmac_sha512(&prints, &[&p[from..LOCKED + 16], &n.to_le_bytes()].concat())[..] != p[LOCKED + 16..] {
            bail!(if n == 1 { "Dia's key doesn't open them".to_string() } else { format!("page {n} is damaged") });
        }
        if n == 1 {
            out.extend(b"SQLite format 3\0");
        }
        out.extend(cc::blocks(1, key, &p[LOCKED..LOCKED + 16], &p[from..LOCKED]).with_context(|| format!("page {n} doesn't open"))?);
        out.extend([0; PAGE - LOCKED]);
    }
    // It has no file beside it any more.
    out[18..20].fill(1);
    Ok(out)
}

fn open(db: &Path, key: &Key, label: &str) -> Result<Connection> {
    let key = key_of(key, label);
    let beside = db.with_extension("db-wal");
    let mut why = anyhow::anyhow!("Dia is writing to them. Quit Dia and try again");
    for _ in 0..5 {
        // Dia may move its newest changes into the main file just now, so that has to be the same before and after.
        let main = std::fs::read(db)?;
        let wal = std::fs::read(&beside).unwrap_or_default();
        if std::fs::read(db)? == main {
            match unlock(&main, &wal, &key) {
                Ok(open) => {
                    let mut c = Connection::open_in_memory()?;
                    c.deserialize_read_exact("main", &open[..], open.len(), true)?;
                    c.pragma_update(None, "temp_store", "MEMORY")?;
                    return Ok(c);
                }
                Err(e) => why = e,
            }
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    Err(why)
}

type Row = HashMap<String, Value>;

/// Every row with the columns that this version of Dia has. A table that it doesn't have is empty.
fn rows(c: &Connection, table: &str) -> Result<Vec<Row>> {
    if !c.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1")?.exists([table])? {
        return Ok(Vec::new());
    }
    let mut q = c.prepare(&format!("SELECT * FROM \"{table}\" ORDER BY rowid"))?;
    let names: Vec<String> = q.column_names().map(str::to_string).collect();
    let all = q.query_map([], |r| names.iter().enumerate().map(|(i, n)| Ok((n.clone(), r.get(i)?))).collect::<rusqlite::Result<Row>>())?;
    Ok(all.collect::<rusqlite::Result<_>>()?)
}

fn text(r: &Row, key: &str) -> String {
    match r.get(key) {
        Some(Value::Text(t)) => t.trim().to_string(),
        Some(Value::Blob(b)) => String::from_utf8_lossy(b).trim().to_string(),
        Some(Value::Integer(n)) => n.to_string(),
        _ => String::new(),
    }
}

fn number(r: &Row, key: &str) -> Option<i64> {
    if let Some(Value::Integer(n)) = r.get(key) { Some(*n) } else { None }
}

// ---------------------------------------------------------------- the sidebar

struct Node {
    id: i64,
    kind: String,
    entity: String,
    space: String,
}

#[derive(Default)]
struct Pane {
    kind: String,
    url: String,
    title: String,
    name: String,
}

struct Reader {
    /// What's under each node, in order. 0: at the top.
    under: HashMap<i64, Vec<Node>>,
    groups: HashMap<String, Row>,
    panes: HashMap<String, Pane>,
    seen: HashSet<i64>,
    /// Favorites, pinned and open tabs of each space.
    lists: BTreeMap<String, [Vec<Item>; 3]>,
    left: Vec<Left>,
}

const LISTS: [&str; 3] = ["favorites", "pinned_container", "window"];

/// An empty tab: nobody misses it.
fn blank(url: &str) -> bool {
    ["", "about:blank", "dia://newtab", "chrome://newtab"].contains(&url.trim_end_matches('/'))
}

/// Dia changed how it writes an address: just the text, or JSON with the text in it.
fn address(url: &str) -> String {
    match serde_json::from_str::<serde_json::Value>(url) {
        Ok(serde_json::Value::String(s)) => s,
        Ok(o) => o["relative"].as_str().or_else(|| o["url"].as_str()).unwrap_or(url).to_string(),
        Err(_) => url.to_string(),
    }
}

impl Reader {
    fn list(&mut self, n: &Node, around: &str) {
        if !self.seen.insert(n.id) {
            return;
        }
        let Some(which) = LISTS.iter().position(|l| *l == n.kind) else { return };
        // Dia only keeps the space of these up to date, not that of the tabs in them.
        let space = if n.space.is_empty() { around.to_string() } else { n.space.clone() };
        for kid in self.under.remove(&n.id).unwrap_or_default() {
            if LISTS.contains(&kid.kind.as_str()) {
                self.list(&kid, &space);
            } else if let Some(i) = self.item(&kid) {
                self.lists.entry(space.clone()).or_default()[which].push(i);
            }
        }
    }

    fn item(&mut self, n: &Node) -> Option<Item> {
        if !self.seen.insert(n.id) {
            return None;
        }
        let kids = self.under.remove(&n.id).unwrap_or_default();
        if n.kind == "group" {
            let children = kids.iter().filter_map(|k| self.item(k)).collect();
            let g = self.groups.get(&n.entity);
            let name = g.map(|g| text(g, "title")).filter(|t| !t.is_empty()).unwrap_or_else(|| "Folder".into());
            let icon: serde_json::Value = g.and_then(|g| serde_json::from_str(&text(g, "icon")).ok()).unwrap_or_default();
            // Dia shows the emoji in front of the name.
            let name = icon["emoji"].as_str().filter(|e| !e.is_empty() && !name.starts_with(e)).map_or(name.clone(), |e| format!("{e} {name}"));
            return Some(Item::Folder { id: n.entity.clone(), name, children });
        }
        let mut pages: Vec<Item> = kids.iter().filter(|k| k.kind == "content_pane").filter_map(|k| self.page(&k.entity)).collect();
        if pages.len() > 1 { Some(Item::Split { id: n.entity.clone(), children: pages }) } else { pages.pop() }
    }

    fn page(&mut self, id: &str) -> Option<Item> {
        let p = self.panes.remove(id)?;
        let shown = [&p.name, &p.title, &p.url].into_iter().find(|s| !s.is_empty()).cloned();
        let why = match p.kind.as_str() {
            "new_tab_page" | "workspace_onboarding" => return None,
            "bookmarks_page" => Some("It's one of Dia's own pages".to_string()),
            "supertab" => Some("It's a chat with Dia, and only Dia can open it".to_string()),
            "notepad" => Some("It's a note in Dia, and only Dia can open it".to_string()),
            "web_content" if blank(&p.url) => return None,
            _ if p.url.is_empty() => Some("Only Dia can open it".to_string()),
            _ => chromium::no_page(&p.url, "dia"),
        };
        if let Some(why) = why {
            let what = shown.unwrap_or_else(|| match p.kind.as_str() { "supertab" => "A chat", "notepad" => "A note", "bookmarks_page" => "Bookmarks", _ => "A tab" }.into());
            self.left.push(Left::new("tab", what, why));
            return None;
        }
        let name = (!p.name.is_empty() && p.name != p.title).then_some(p.name);
        Some(Item::Tab { id: id.into(), url: p.url, title: shown.unwrap_or_default(), name })
    }
}

/// Adds the profile's spaces to `found`. The answer is its groups that were closed but kept.
fn sidebar(c: &Connection, profile: &str, found: &mut Found) -> Result<Vec<Item>> {
    let mut r = Reader { under: HashMap::new(), groups: HashMap::new(), panes: HashMap::new(), seen: HashSet::new(), lists: BTreeMap::new(), left: Vec::new() };
    let mut nodes = rows(c, "nodes")?;
    if nodes.is_empty() && rows(c, "grdb_migrations")?.is_empty() {
        bail!("this version of Dia keeps them another way");
    }
    nodes.sort_by_key(|n| (number(n, "order"), number(n, "id")));
    // Under something deleted nothing says that it's deleted too, so reading goes from the top down.
    for n in nodes.iter().filter(|n| matches!(n.get("deleted_at"), None | Some(Value::Null))) {
        let Some(id) = number(n, "id") else { continue };
        r.under.entry(number(n, "parent_id").unwrap_or(0)).or_default().push(Node { id, kind: text(n, "kind"), entity: text(n, "entity_id"), space: text(n, "space_id") });
    }
    r.groups = rows(c, "tab_groups")?.into_iter().map(|g| (text(&g, "id"), g)).collect();
    r.panes = rows(c, "content_panes")?.iter().map(|p| (text(p, "id"), Pane { kind: text(p, "variant"), name: text(p, "custom_title"), ..Default::default() })).collect();
    for w in rows(c, "web_contents")? {
        if let Some(p) = r.panes.get_mut(&text(&w, "content_pane_id")) {
            (p.url, p.title) = (address(&text(&w, "url")), text(&w, "title"));
        }
    }
    for t in ["supertabs", "notepad_panes"] {
        for w in rows(c, t)? {
            if let Some(p) = r.panes.get_mut(&text(&w, "content_pane_id")) {
                p.title = text(&w, "title");
            }
        }
    }

    let mut closed = Vec::new();
    for n in r.under.remove(&0).unwrap_or_default() {
        match n.kind.as_str() {
            k if LISTS.contains(&k) => r.list(&n, ""),
            "group" => closed.extend(r.item(&n)),
            _ => {
                if let Some(Item::Tab { url, title, .. }) = r.item(&n) {
                    r.left.push(Left::new("tab", if title.is_empty() { url } else { title }, "Dia keeps it in its files but shows it in no space"));
                }
            }
        }
    }

    let mut spaces = rows(c, "spaces")?;
    spaces.sort_by_key(|s| (text(s, "creation_date"), text(s, "id")));
    // Only a check on what was read, so nothing stays behind over it.
    found.raw = raw(c, found.raw, spaces.len()).unwrap_or_else(|e| {
        crate::log::line("import", format!("dia: couldn't count what's in its file: {e:#}"));
        Count { spaces: found.raw.spaces + spaces.len(), ..found.raw }
    });
    let known: Vec<String> = spaces.iter().map(|s| text(s, "id")).collect();
    if spaces.is_empty() && !r.lists.is_empty() {
        spaces.push(Row::new());
        found.raw.spaces += 1;
    }
    // What belongs to no space that there is goes to the first one.
    let strays: Vec<String> = r.lists.keys().filter(|k| !known.contains(k)).cloned().collect();
    let mut stray: [Vec<Item>; 3] = Default::default();
    for s in strays {
        for (all, more) in stray.iter_mut().zip(r.lists.remove(&s).unwrap_or_default()) {
            all.extend(more);
        }
    }
    let mut tiles = Vec::new();
    for (i, s) in spaces.iter().enumerate() {
        let [mut favorites, mut pinned, mut open] = r.lists.remove(&text(s, "id")).unwrap_or_default();
        if i == 0 {
            let [f, p, o] = std::mem::take(&mut stray);
            favorites.extend(f);
            pinned.extend(p);
            open.extend(o);
        }
        let name = text(s, "title");
        // Favorites go to the first space of their logins; another space with the same logins keeps its own.
        if i == 0 {
            tiles = favorites;
        } else if !favorites.is_empty() {
            found.notes.push(format!("The favorites of {name} are at the top of its pinned tabs."));
            pinned.splice(0..0, favorites);
        }
        let strength = if let Some(Value::Real(n)) = s.get("theme_intensity") { Some(*n) } else { None };
        found.spaces.push(FoundSpace { id: format!("{profile}:{}", text(s, "id")), name, profile: profile.into(), icon: None, theme: theme(&text(s, "theme"), strength), pinned, open });
    }
    if !spaces.is_empty() {
        found.favorites.push((profile.into(), tiles));
    }
    if !rows(c, "live_folders")?.is_empty() {
        found.notes.push("Live folders came over with the tabs that were in them, but they don't fetch new ones.".into());
    }
    found.left.append(&mut r.left);
    Ok(closed)
}

/// The sidebar counted by the database itself, added to what the other profiles have.
fn raw(c: &Connection, so_far: Count, spaces: usize) -> Result<Count> {
    let blank = "('', 'about:blank', 'about:blank/', 'dia://newtab', 'dia://newtab/', 'chrome://newtab', 'chrome://newtab/')";
    let count = |what: &str| -> Result<usize> {
        let sql = format!(
            "WITH RECURSIVE live(id, kind, entity, shut) AS (
               SELECT id, kind, entity_id, kind = 'group' FROM nodes WHERE parent_id IS NULL AND deleted_at IS NULL
               UNION SELECT n.id, n.kind, n.entity_id, l.shut FROM nodes n JOIN live l ON n.parent_id = l.id WHERE n.deleted_at IS NULL),
             pages(tab) AS (
               SELECT n.parent_id FROM live l JOIN nodes n ON n.id = l.id JOIN content_panes p ON p.id = l.entity
               WHERE l.kind = 'content_pane' AND NOT l.shut AND p.variant NOT IN ('new_tab_page', 'workspace_onboarding')
                 AND (p.variant <> 'web_content' OR EXISTS (SELECT 1 FROM web_contents w WHERE w.content_pane_id = p.id AND w.url NOT IN {blank}))),
             sites(tab) AS (
               SELECT n.parent_id FROM live l JOIN nodes n ON n.id = l.id JOIN web_contents w ON w.content_pane_id = l.entity
               WHERE l.kind = 'content_pane' AND NOT l.shut AND w.url NOT IN {blank} AND w.url NOT LIKE 'dia:%' AND w.url NOT LIKE 'chrome%:%' AND w.url NOT LIKE 'about:%'
               GROUP BY n.id)
             {what}"
        );
        Ok(c.query_row(&sql, [], |r| r.get::<_, i64>(0))? as usize)
    };
    Ok(Count {
        tabs: so_far.tabs + count("SELECT count(*) FROM pages")?,
        folders: so_far.folders + count("SELECT count(*) FROM live WHERE kind = 'group' AND NOT shut")?,
        splits: so_far.splits + count("SELECT count(*) FROM (SELECT tab FROM sites GROUP BY tab HAVING count(*) > 1)")?,
        spaces: so_far.spaces + spaces,
    })
}

/// Dia has eight colours and keeps only their names.
fn theme(name: &str, strength: Option<f64>) -> Option<Theme> {
    let color: Rgb = match name {
        "red" => [0.93, 0.33, 0.31],
        "orange" => [0.96, 0.58, 0.24],
        "yellow" => [0.95, 0.79, 0.28],
        "green" => [0.35, 0.73, 0.45],
        "blue" => [0.29, 0.56, 0.95],
        "pink" => [0.94, 0.47, 0.69],
        "purple" => [0.61, 0.44, 0.91],
        _ => return None,
    };
    colors(&[color], None, strength)
}

#[cfg(test)]
#[path = "moving_dia_tests.rs"]
mod tests;
