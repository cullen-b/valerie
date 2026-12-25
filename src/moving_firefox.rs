//! What every browser built on Firefox keeps the same way: its profiles, bookmarks, history, containers, cookies and
//! passwords. Its files are only read, databases from a private copy. The key to the passwords lies beside them, so the
//! system asks for nothing, unless the person set a primary password.
use crate::import::Visited;
use crate::moving::{title, Item, Left};
use crate::moving_chromium::{cc, copy_of, store_search, Password, Passwords, NOT_OPENED};
use crate::platform::Cookie;
use anyhow::{bail, Context, Result};
use base64::Engine;
use serde_json::Value;
use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};

const B64: base64::engine::GeneralPurpose = base64::engine::general_purpose::STANDARD;

// ---------------------------------------------------------------- profiles

/// The profiles in profiles.ini that were ever used: name and folder, the one that the browser opens first.
pub fn profiles(root: &Path) -> Vec<(String, PathBuf)> {
    let text = std::fs::read_to_string(root.join("profiles.ini")).unwrap_or_default();
    let mut sections: Vec<(String, HashMap<String, String>)> = Vec::new();
    for line in text.lines().map(str::trim) {
        if let Some(name) = line.strip_prefix('[').and_then(|l| l.strip_suffix(']')) {
            sections.push((name.into(), HashMap::new()));
        } else if let (Some((k, v)), Some(s)) = (line.split_once('='), sections.last_mut()) {
            s.1.insert(k.trim().into(), v.trim().into());
        }
    }
    let place = |p: &str| if p.starts_with('/') { PathBuf::from(p) } else { root.join(p) };
    // Each copy of the app has a default of its own, which counts before the older common one.
    let opened: HashSet<PathBuf> = sections.iter().filter(|s| s.0.starts_with("Install")).filter_map(|s| s.1.get("Default")).map(|p| place(p)).collect();
    let mut all: Vec<(u8, std::cmp::Reverse<Option<std::time::SystemTime>>, String, PathBuf)> = Vec::new();
    for (_, s) in sections.iter().filter(|s| s.0.starts_with("Profile")) {
        let Some(dir) = s.get("Path").map(|p| place(p)).filter(|d| d.join("places.sqlite").is_file()) else { continue };
        let rank = if opened.contains(&dir) { 0 } else if s.get("Default").is_some_and(|d| d == "1") { 1 } else { 2 };
        all.push((rank, std::cmp::Reverse(last_used(&dir)), s.get("Name").cloned().unwrap_or_default(), dir));
    }
    all.sort();
    // Newer profiles are only in a list of their own, which the first of them names.
    let mut out: Vec<(String, PathBuf)> = Vec::new();
    for (_, _, name, dir) in all {
        let store = sections.iter().filter(|s| s.1.get("Path").is_some_and(|p| place(p) == dir)).find_map(|s| s.1.get("StoreID")).cloned();
        let members = store.map(|id| group(&root.join("Profile Groups").join(format!("{id}.sqlite")))).unwrap_or_default();
        let mut members: Vec<(String, PathBuf)> = members.into_iter().map(|(name, path)| (name, place(&path))).collect();
        // The one that opens first stays first.
        members.sort_by_key(|m| m.1 != dir);
        if !members.iter().any(|m| m.1 == dir) {
            members.insert(0, (name, dir));
        }
        for m in members {
            if m.1.join("places.sqlite").is_file() && !out.iter().any(|o| o.1 == m.1) {
                out.push(m);
            }
        }
    }
    out
}

/// Names and folders of the profiles in one of Firefox's lists.
fn group(list: &Path) -> Vec<(String, String)> {
    let read = || -> Result<Vec<(String, String)>> {
        let (_copy, c) = copy_of(list)?;
        let mut q = c.prepare("SELECT name, path FROM Profiles ORDER BY id")?;
        let rows = q.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(rows)
    };
    if !list.is_file() {
        return Vec::new();
    }
    read().unwrap_or_else(|e| {
        crate::log::line("import", format!("couldn't read the list of profiles: {e:#}"));
        Vec::new()
    })
}

/// When the browser last wrote to a profile.
pub fn last_used(profile: &Path) -> Option<std::time::SystemTime> {
    ["places.sqlite-wal", "places.sqlite", "prefs.js"].iter().filter_map(|f| profile.join(f).metadata().and_then(|m| m.modified()).ok()).max()
}

/// A setting that the person changed (prefs.js holds only those), as JSON.
pub fn pref(profile: &Path, name: &str) -> Option<Value> {
    let text = std::fs::read_to_string(profile.join("prefs.js")).ok()?;
    let start = format!("user_pref(\"{name}\", ");
    text.lines().filter_map(|l| l.trim().strip_prefix(&start)?.strip_suffix(");")).next_back().and_then(|v| serde_json::from_str(v).ok())
}

// ---------------------------------------------------------------- its compressed files

/// Reads one of Firefox's compressed JSON files: 8 bytes that say so, the length, and one LZ4 block.
pub fn json(path: &Path) -> Result<Value> {
    let data = std::fs::read(path)?;
    if data.starts_with(b"mozEnc0") {
        bail!("it's encrypted");
    }
    let rest = data.strip_prefix(b"mozLz40\0").context("it isn't in the form that Valerie knows")?;
    let (size, block) = rest.split_first_chunk::<4>().context("it's cut off")?;
    Ok(serde_json::from_slice(&unpack(block, u32::from_le_bytes(*size) as usize)?)?)
}

fn unpack(b: &[u8], size: usize) -> Result<Vec<u8>> {
    // LZ4 can't make more than 255 bytes of one, so a damaged length doesn't take all memory.
    if size > b.len().saturating_mul(255).saturating_add(64) {
        bail!("its length is wrong");
    }
    let mut out: Vec<u8> = Vec::with_capacity(size);
    let mut i = 0;
    let more = |i: &mut usize, mut n: usize| -> Result<usize> {
        if n == 15 {
            loop {
                let x = *b.get(*i).context("it's cut off")?;
                *i += 1;
                n += x as usize;
                if x != 255 {
                    break;
                }
            }
        }
        Ok(n)
    };
    while i < b.len() {
        let token = b[i] as usize;
        i += 1;
        let plain = more(&mut i, token >> 4)?;
        out.extend_from_slice(b.get(i..i + plain).context("it's cut off")?);
        i += plain;
        if i >= b.len() {
            break;
        }
        let back = u16::from_le_bytes([b[i], *b.get(i + 1).context("it's cut off")?]) as usize;
        i += 2;
        let n = more(&mut i, token & 15)? + 4;
        if back == 0 || back > out.len() || out.len() + n > size {
            bail!("it's damaged");
        }
        for _ in 0..n {
            out.push(out[out.len() - back]);
        }
    }
    if out.len() != size {
        bail!("it's damaged");
    }
    Ok(out)
}

// ---------------------------------------------------------------- addresses

pub enum Page {
    /// Nothing is lost without it.
    Blank,
    Real(String),
    /// Why it has no page outside the browser.
    No(String),
}

pub fn page(url: &str, browser: &str) -> Page {
    let name = title(browser);
    let url = url.strip_prefix("view-source:").unwrap_or(url);
    // The reader shows a page of its own around the real one.
    if let Some(inner) = url.strip_prefix("about:reader?").and_then(|q| url::form_urlencoded::parse(q.as_bytes()).find(|(k, _)| k == "url").map(|(_, v)| v.into_owned())) {
        return Page::Real(inner);
    }
    if ["", "about:blank", "about:newtab", "about:home", "about:privatebrowsing", "about:welcome"].contains(&url) {
        return Page::Blank;
    }
    match url.split(':').next().unwrap_or_default().to_ascii_lowercase().as_str() {
        "about" | "chrome" | "resource" => Page::No(format!("It's one of {name}'s own pages")),
        "moz-extension" => Page::No(format!("It's a page of an extension in {name}")),
        "blob" | "javascript" => Page::No(format!("{name} made it while a page was open, so it has no address of its own")),
        _ => Page::Real(url.into()),
    }
}

// ---------------------------------------------------------------- bookmarks and history

/// The folder of help pages that Firefox makes by itself.
fn stock(i: &Item) -> bool {
    let theirs = |url: &str| ["www.mozilla.org", "support.mozilla.org"].contains(&crate::filters::host_of(url));
    matches!(i, Item::Folder { name, children, .. } if name.contains("Firefox") && !children.is_empty() && children.iter().all(|c| matches!(c, Item::Tab { url, .. } if theirs(url))))
}

pub fn bookmarks(profile: &Path) -> Result<Vec<Item>> {
    let db = profile.join("places.sqlite");
    if !db.is_file() {
        return Ok(Vec::new());
    }
    let (_copy, c) = copy_of(&db)?;
    let mut q = c.prepare("SELECT b.id, b.parent, b.type, COALESCE(b.title, ''), b.guid, COALESCE(p.url, '') FROM moz_bookmarks b LEFT JOIN moz_places p ON p.id = b.fk ORDER BY b.parent, b.position, b.id")?;
    let rows: Vec<(i64, i64, i64, String, String, String)> = q.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?)))?.collect::<rusqlite::Result<_>>()?;
    let mut inside: HashMap<i64, Vec<&(i64, i64, i64, String, String, String)>> = HashMap::new();
    for r in &rows {
        inside.entry(r.1).or_default().push(r);
    }
    let from = profile.file_name().unwrap_or_default().to_string_lossy().into_owned();
    fn list(at: i64, inside: &HashMap<i64, Vec<&(i64, i64, i64, String, String, String)>>, from: &str, depth: usize) -> Vec<Item> {
        if depth > 200 {
            return Vec::new();
        }
        let one = |r: &&(i64, i64, i64, String, String, String)| {
            let (name, id) = (r.3.clone(), format!("bookmark:{from}:{}", r.4));
            match r.2 {
                // place: is a saved search in Firefox's own library.
                1 if !r.5.is_empty() && !r.5.starts_with("place:") => Some(Item::Tab { id, url: r.5.clone(), title: name.clone(), name: (!name.is_empty()).then_some(name) }),
                2 => Some(Item::Folder { id, name: if name.is_empty() { "Folder".into() } else { name }, children: list(r.0, inside, from, depth + 1) }),
                _ => None,
            }
        };
        inside.get(&at).into_iter().flatten().filter_map(one).collect()
    }
    // What's on the bookmarks bar comes first, as it is; the others stay in a folder with their name. Tags are a root too, with
    // a second copy of each bookmark, so they aren't here.
    let mut out = Vec::new();
    for (guid, name) in [("toolbar_____", ""), ("menu________", "Bookmarks Menu"), ("unfiled_____", "Other Bookmarks"), ("mobile______", "Mobile Bookmarks")] {
        let items = rows.iter().find(|r| r.4 == guid).map(|r| list(r.0, &inside, &from, 0)).unwrap_or_default();
        let items: Vec<Item> = items.into_iter().filter(|i| !stock(i)).collect();
        if name.is_empty() {
            out.extend(items);
        } else if !items.is_empty() {
            out.push(Item::Folder { id: format!("bookmark:{from}:{guid}"), name: name.into(), children: items });
        }
    }
    Ok(out)
}

/// The tags on its bookmarks, which Valerie doesn't have.
pub fn tags(profile: &Path) -> Option<Left> {
    let db = profile.join("places.sqlite");
    let (_copy, c) = db.is_file().then(|| copy_of(&db).ok())??;
    let n: i64 = c
        .query_row("SELECT count(DISTINCT b.fk) FROM moz_bookmarks b JOIN moz_bookmarks tag ON b.parent = tag.id JOIN moz_bookmarks root ON tag.parent = root.id WHERE root.guid = 'tags________' AND b.fk IS NOT NULL", [], |r| r.get(0))
        .ok()?;
    (n > 0).then(|| Left::new("other", if n == 1 { "The tags of 1 bookmark".into() } else { format!("The tags of {n} bookmarks") }, "Bookmarks in Valerie have no tags. The bookmarks themselves came over"))
}

/// Its pages, newest first.
pub fn history(profile: &Path) -> Result<Vec<Visited>> {
    let db = profile.join("places.sqlite");
    if !db.is_file() {
        return Ok(Vec::new());
    }
    let (_copy, c) = copy_of(&db)?;
    let mut q = c.prepare("SELECT url, COALESCE(title, ''), visit_count, COALESCE(last_visit_date, 0) FROM moz_places WHERE hidden = 0 AND visit_count > 0 AND url LIKE 'http%' ORDER BY last_visit_date DESC")?;
    let rows = q.query_map([], |r| Ok(Visited { url: r.get(0)?, title: r.get(1)?, visits: r.get::<_, i64>(2)?.clamp(1, 1_000_000) as u32, last: (r.get::<_, i64>(3)? / 1_000_000).max(0) as u64 }))?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

/// The person's extensions, each with a search for it in the Chrome Web Store.
pub fn extensions(profile: &Path) -> Vec<Left> {
    let all: Value = std::fs::read(profile.join("extensions.json")).ok().and_then(|t| serde_json::from_slice(&t).ok()).unwrap_or_default();
    let mine = |a: &&Value| a["type"] == "extension" && a["location"] == "app-profile" && a["hidden"] != true;
    let mut out: Vec<Left> = all["addons"]
        .as_array()
        .into_iter()
        .flatten()
        .filter(mine)
        .map(|a| {
            let name = a["defaultLocale"]["name"].as_str().or(a["id"].as_str()).unwrap_or("An extension").to_string();
            let link = store_search(&name);
            let mut l = Left::new("extension", name, "Extensions can't be copied from another browser. Look for it in the Chrome Web Store");
            l.link = Some(link);
            l
        })
        .collect();
    out.sort_by_key(|l| l.what.to_lowercase());
    out
}

// ---------------------------------------------------------------- containers and cookies

/// The person's containers in their order: number and name.
pub fn containers(profile: &Path) -> Vec<(u32, String)> {
    let all: Value = std::fs::read(profile.join("containers.json")).ok().and_then(|t| serde_json::from_slice(&t).ok()).unwrap_or_default();
    let one = |c: &Value| {
        let id = u32::try_from(c["userContextId"].as_u64()?).ok().filter(|i| *i > 0)?;
        if c["public"] != true {
            return None;
        }
        // The four it comes with have no name of their own in the file.
        let stock = ["Personal", "Work", "Banking", "Shopping"].get(id as usize - 1);
        let name = c["name"].as_str().map(str::trim).filter(|n| !n.is_empty()).map(str::to_string).or(stock.map(|s| s.to_string()));
        Some((id, name.unwrap_or_else(|| format!("Container {id}"))))
    };
    all["identities"].as_array().into_iter().flatten().filter_map(one).collect()
}

/// The icon and the color of each container, by the names that Firefox has for them.
pub fn container_looks(profile: &Path) -> HashMap<u32, (String, String)> {
    let all: Value = std::fs::read(profile.join("containers.json")).ok().and_then(|t| serde_json::from_slice(&t).ok()).unwrap_or_default();
    let word = |c: &Value, k: &str| c[k].as_str().unwrap_or_default().to_string();
    all["identities"].as_array().into_iter().flatten().filter_map(|c| Some((u32::try_from(c["userContextId"].as_u64()?).ok()?, (word(c, "icon"), word(c, "color"))))).collect()
}

/// The container that a cookie belongs to (0: none), unless it's one kept apart for a site inside another.
fn container_of(attributes: &str) -> Option<u32> {
    let mut id = 0;
    for (k, v) in url::form_urlencoded::parse(attributes.trim_start_matches('^').as_bytes()) {
        match &*k {
            "userContextId" => id = v.parse().ok()?,
            "partitionKey" | "firstPartyDomain" | "privateBrowsingId" | "geckoViewSessionContextId" if !v.is_empty() && v != "0" => return None,
            _ => {}
        }
    }
    Some(id)
}

fn same_site(n: i64) -> String {
    // 256: the site didn't say.
    match n {
        0 => "none",
        1 => "lax",
        2 => "strict",
        _ => "",
    }
    .into()
}

/// The cookies that are still good, by container. Those that end with the browser are only in its session file.
pub fn cookies(profile: &Path, now: f64) -> Result<BTreeMap<u32, Vec<Cookie>>> {
    let mut out: BTreeMap<u32, Vec<Cookie>> = BTreeMap::new();
    let db = profile.join("cookies.sqlite");
    if db.is_file() {
        let (_copy, c) = copy_of(&db)?;
        let version: i64 = c.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        let mut q = c.prepare("SELECT originAttributes, host, name, value, path, expiry, isSecure, isHttpOnly, sameSite FROM moz_cookies")?;
        let mut rows = q.query([])?;
        while let Some(r) = rows.next()? {
            let Some(container) = container_of(&r.get::<_, String>(0)?) else { continue };
            // Milliseconds since version 16, seconds before.
            let expires = r.get::<_, i64>(5)? as f64 / if version >= 16 { 1000.0 } else { 1.0 };
            if expires <= now {
                continue;
            }
            out.entry(container).or_default().push(Cookie { domain: r.get(1)?, name: r.get(2)?, value: r.get(3)?, path: r.get(4)?, expires, secure: r.get(6)?, http_only: r.get(7)?, same_site: same_site(r.get(8)?) });
        }
    }
    for c in session(profile).and_then(|mut s| s.get_mut("cookies").map(Value::take)).unwrap_or_default().as_array().into_iter().flatten() {
        let a = &c["originAttributes"];
        let apart = ["partitionKey", "firstPartyDomain", "geckoViewSessionContextId"].iter().any(|k| a[*k].as_str().is_some_and(|v| !v.is_empty())) || a["privateBrowsingId"].as_u64().unwrap_or(0) > 0;
        let (Some(host), false) = (c["host"].as_str(), apart) else { continue };
        let text = |k: &str| c[k].as_str().unwrap_or_default().to_string();
        let new = Cookie { domain: host.into(), name: text("name"), value: text("value"), path: c["path"].as_str().unwrap_or("/").into(), expires: 0.0, secure: c["secure"] == true, http_only: c["httponly"] == true, same_site: same_site(c["sameSite"].as_i64().unwrap_or(256)) };
        let all = out.entry(a["userContextId"].as_u64().unwrap_or(0) as u32).or_default();
        if !all.iter().any(|o| o.name == new.name && o.domain == new.domain && o.path == new.path) {
            all.push(new);
        }
    }
    Ok(out)
}

fn session_files(profile: &Path) -> Vec<PathBuf> {
    let kept = profile.join("sessionstore-backups");
    let mut files: Vec<PathBuf> = vec![profile.join("sessionstore.jsonlz4"), kept.join("recovery.jsonlz4"), kept.join("recovery.baklz4")];
    files.sort_by_key(|f| std::cmp::Reverse(f.metadata().and_then(|m| m.modified()).ok()));
    files.push(kept.join("previous.jsonlz4"));
    files
}

/// Whether it has any file of its windows, readable or not.
pub fn has_session(profile: &Path) -> bool {
    session_files(profile).iter().any(|f| f.is_file())
}

/// The windows as they were last saved: the file from a clean end, or the one that a running browser keeps.
pub fn session(profile: &Path) -> Option<Value> {
    session_files(profile).iter().filter(|f| f.is_file()).find_map(|f| json(f).ok())
}

// ---------------------------------------------------------------- the keys to its passwords

/// The parts of one level of a DER structure: tag and contents.
fn der(mut b: &[u8]) -> Option<Vec<(u8, &[u8])>> {
    let mut out = Vec::new();
    while let [tag, len, rest @ ..] = b {
        let (len, rest) = if len & 0x80 == 0 {
            (*len as usize, rest)
        } else {
            let (size, rest) = rest.split_at_checked((len & 0x7f) as usize).filter(|(s, _)| s.len() <= 4)?;
            (size.iter().fold(0, |n, x| n << 8 | *x as usize), rest)
        };
        let (value, rest) = rest.split_at_checked(len)?;
        out.push((*tag, value));
        b = rest;
    }
    b.is_empty().then_some(out)
}

const PBES2: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x05, 0x0d];
const PBE_3DES: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x0c, 0x05, 0x01, 0x03];
const DES3_CBC: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x03, 0x07];
const AES256_CBC: &[u8] = &[0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x01, 0x2a];
/// The two kinds of key (CKK_DES3 and CKK_AES). Both have the same id, so the kind tells them apart.
const DES3: &[u8] = &[0, 0, 0, 0x15];
const AES: &[u8] = &[0, 0, 0, 0x1f];

struct Row {
    kind: Vec<u8>,
    id: Vec<u8>,
    label: Vec<u8>,
    key: Vec<u8>,
}

/// The opened keys of a profile. Never printed.
struct Keys(Vec<Row>);

enum Locked {
    /// The person set a primary password.
    Primary,
    Other(anyhow::Error),
}

impl From<anyhow::Error> for Locked {
    fn from(e: anyhow::Error) -> Self {
        Locked::Other(e)
    }
}

/// Opens a value of key4.db. `primary` is the primary password, empty when there is none.
fn open(blob: &[u8], salt: &[u8], primary: &str) -> Option<Vec<u8>> {
    let top = der(der(blob)?.first()?.1)?;
    let [(_, algorithm), (_, locked)] = top[..] else { return None };
    let algorithm = der(algorithm)?;
    let [(_, how), (_, with)] = algorithm[..] else { return None };
    let with = der(with)?;
    let number = |b: &[u8]| b.iter().fold(0u32, |n, x| n << 8 | *x as u32);
    let start = if salt.len() == 48 { <sha2::Sha384 as sha2::Digest>::digest([salt, primary.as_bytes()].concat()).to_vec() } else { cc::sha1(&[salt, primary.as_bytes()].concat()).to_vec() };
    if how == PBES2 {
        let derive = der(der(with.first()?.1)?.get(1)?.1)?;
        let cipher = der(with.get(1)?.1)?;
        let (salt, rounds) = (derive.first()?.1, number(derive.get(1)?.1));
        let key = cc::pbkdf2_sha256(&start, salt, rounds)?;
        // NSS takes the header of the field for a part of it.
        let iv = [&[4, 14], cipher.get(1)?.1].concat();
        return (cipher.first()?.1 == AES256_CBC).then(|| cc::open(cc::AES, &key, &iv, locked))?;
    }
    if how != PBE_3DES {
        return None;
    }
    let (salt, rounds) = (with.first()?.1, number(with.get(1)?.1));
    let mut hash = cc::sha1(&[&start, salt].concat());
    for _ in 1..rounds {
        hash = cc::sha1(&hash);
    }
    let mut wide = salt.to_vec();
    wide.resize(20.max(salt.len()), 0);
    let mac = |d: &[u8]| cc::hmac_sha1(&hash, d);
    let k = [mac(&[&wide[..], salt].concat()), mac(&[&mac(&wide)[..], salt].concat())].concat();
    cc::open(cc::DES3, &k[..24], &k[32..], locked)
}

impl Keys {
    fn read(profile: &Path, primary: &str) -> Result<Self, Locked> {
        let (_copy, c) = copy_of(&profile.join("key4.db"))?;
        let bad = |e: rusqlite::Error| Locked::Other(e.into());
        let (salt, check): (Vec<u8>, Vec<u8>) = c.query_row("SELECT CAST(item1 AS BLOB), CAST(item2 AS BLOB) FROM metaData WHERE id = 'password'", [], |r| Ok((r.get(0)?, r.get(1)?))).map_err(bad)?;
        if open(&check, &salt, primary).as_deref() != Some(b"password-check") {
            return Err(Locked::Primary);
        }
        let mut q = c.prepare("SELECT CAST(a100 AS BLOB), CAST(a102 AS BLOB), CAST(COALESCE(a3, '') AS BLOB), CAST(a11 AS BLOB) FROM nssPrivate WHERE a11 IS NOT NULL").map_err(bad)?;
        let rows = q.query_map([], |r| Ok(Row { kind: r.get(0)?, id: r.get(1)?, label: r.get(2)?, key: r.get(3)? })).map_err(bad)?;
        let opened = rows.filter_map(Result::ok).filter_map(|mut r| {
            r.key = open(&r.key, &salt, primary)?;
            Some(r)
        });
        Ok(Self(opened.collect()))
    }

    /// Opens a username or password of logins.json.
    fn field(&self, text: &str) -> Result<String> {
        let blob = B64.decode(text).ok().context("it's damaged")?;
        let parts = || -> Option<(Vec<u8>, Vec<u8>, Vec<u8>, Vec<u8>)> {
            let top = der(der(&blob)?.first()?.1)?;
            let how = der(top.get(1)?.1)?;
            Some((top.first()?.1.to_vec(), how.first()?.1.to_vec(), how.get(1)?.1.to_vec(), top.get(2)?.1.to_vec()))
        };
        let (id, how, iv, locked) = parts().context("it's damaged")?;
        let (kind, cipher) = match &how[..] {
            DES3_CBC => (DES3, cc::DES3),
            AES256_CBC => (AES, cc::AES),
            _ => bail!("it's locked in a way Valerie doesn't know"),
        };
        let key = self.0.iter().find(|k| k.id == id && k.kind == kind).context("its key is missing")?;
        String::from_utf8(cc::open(cipher, &key.key, &iv, &locked).context("it can't be opened with this key")?).ok().context("it isn't text")
    }

    /// Opens a username and password of logins.db.
    fn pair(&self, jwe: &str) -> Result<(String, String)> {
        let key = self.0.iter().find(|k| k.label == b"as-logins-key").context("its key is missing")?;
        let url = base64::engine::general_purpose::URL_SAFE_NO_PAD;
        let parts: Vec<Vec<u8>> = jwe.split('.').map(|p| url.decode(p).unwrap_or_default()).collect();
        let [_, _, iv, locked, _] = &parts[..] else { bail!("it's damaged") };
        let v: Value = cc::open_gcm(&key.key, iv, locked).and_then(|t| serde_json::from_slice(&t).ok()).context("it can't be opened with this key")?;
        Ok((v["u"].as_str().unwrap_or_default().into(), v["p"].as_str().context("it has no password")?.into()))
    }
}

/// All saved logins of a profile (its containers share them).
pub fn passwords(profile: &Path, browser: &str) -> Result<Passwords> {
    let new = pref(profile, "signon.storage.rust.active") == Some(Value::Bool(true));
    let (old_file, new_file) = (profile.join("logins.json"), profile.join("logins.db"));
    let mut out = Passwords::default();
    if !(if new { &new_file } else { &old_file }).is_file() {
        return Ok(out);
    }
    let name = title(browser);
    let keys = Keys::read(profile, "").map_err(|e| match e {
        Locked::Primary => anyhow::anyhow!("{name} locks its passwords with a primary password. Turn that off in {name}'s privacy settings, then unlock them here"),
        Locked::Other(e) => e.context(format!("Valerie couldn't read the key to {name}'s passwords")),
    })?;
    let mut add = |site: &str, opened: Result<(String, String)>, changed: u64| {
        // Its own key for syncing isn't a login of the person's.
        if site.starts_with("chrome://") {
            return;
        }
        out.rows += 1;
        let host = url::Url::parse(site).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_else(|| "a login".into());
        let Some(origin) = crate::passwords::origin_of(site) else {
            return out.left.push(Left::new("login", host, "It has no site's address"));
        };
        match opened {
            Ok((username, password)) => out.add(Password { origin, username, password, modified: changed / 1000 }, host),
            Err(e) => out.left.push(Left::new("login", host, format!("{NOT_OPENED}: {e}"))),
        }
    };
    if new {
        let (_copy, c) = copy_of(&new_file)?;
        let sql = "SELECT origin, secFields, timePasswordChanged FROM loginsL WHERE is_deleted = 0 UNION ALL SELECT origin, secFields, timePasswordChanged FROM loginsM WHERE is_overridden = 0 AND guid NOT IN (SELECT guid FROM loginsL)";
        let mut q = c.prepare(sql)?;
        let mut rows = q.query([])?;
        while let Some(r) = rows.next()? {
            add(&r.get::<_, String>(0)?, keys.pair(&r.get::<_, String>(1)?), r.get::<_, i64>(2)?.max(0) as u64);
        }
    } else {
        let all: Value = serde_json::from_slice(&std::fs::read(&old_file)?).context("its logins.json is damaged")?;
        for l in all["logins"].as_array().into_iter().flatten().filter(|l| l["deleted"] != true) {
            let field = |k: &str| keys.field(l[k].as_str().unwrap_or_default());
            add(l["hostname"].as_str().unwrap_or_default(), field("encryptedUsername").and_then(|u| Ok((u, field("encryptedPassword")?))), l["timePasswordChanged"].as_u64().unwrap_or(0));
        }
    }
    Ok(out)
}

#[cfg(test)]
#[path = "moving_firefox_tests.rs"]
mod tests;
