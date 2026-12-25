//! What every browser built on Chromium keeps the same way: bookmarks, history, passwords and cookies. Its files are only
//! read, from a private copy that's deleted straight after. Passwords and cookies are locked with a key from the Keychain.
use crate::import::Visited;
use crate::moving::{title, Found, Item, Left};
use crate::platform::Cookie;
use anyhow::{bail, Context, Result};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

pub fn profile_folders(user_data: &Path) -> Vec<String> {
    let mut all: Vec<(u32, String)> = std::fs::read_dir(user_data)
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| {
            let n = e.file_name().to_string_lossy().into_owned();
            Some((if n == "Default" { 0 } else { n.strip_prefix("Profile ")?.parse().ok()? }, n))
        })
        .collect();
    all.sort();
    all.into_iter().map(|x| x.1).collect()
}

pub fn profile_names(user_data: &Path) -> BTreeMap<String, String> {
    let state: Value = std::fs::read(user_data.join("Local State")).ok().and_then(|t| serde_json::from_slice(&t).ok()).unwrap_or_default();
    state["profile"]["info_cache"].as_object().into_iter().flatten().filter_map(|(k, v)| Some((k.clone(), v["name"].as_str()?.trim().to_string()))).filter(|x| !x.1.is_empty()).collect()
}

/// A name the browser made up ("Person 1", "Default"), not one that somebody chose.
pub fn is_stock_name(name: &str) -> bool {
    name == "Default" || name.starts_with("Your ") || ["Person ", "Profile "].iter().any(|p| name.strip_prefix(p).is_some_and(|n| n.chars().all(|c| c.is_ascii_digit())))
}

/// Why an address has no page outside the browser it's from.
pub fn no_page(url: &str, browser: &str) -> Option<String> {
    let scheme = url.split(':').next().unwrap_or_default().to_ascii_lowercase();
    let name = title(browser);
    match scheme.as_str() {
        "" => Some(format!("{name} has no address for it")),
        "chrome" | "chrome-untrusted" | "chrome-native" | "about" | "resource" | "devtools" => Some(format!("It's one of {name}'s own pages")),
        s if s == browser => Some(format!("It's one of {name}'s own pages")),
        "chrome-extension" | "moz-extension" => Some(format!("It's a page of {name} extension", name = if name.starts_with(['A', 'E', 'I', 'O', 'U']) { format!("an {name}") } else { format!("a {name}") })),
        "blob" => Some(format!("{name} made it while a page was open, so it has no address of its own")),
        _ => None,
    }
}

/// Bookmarks, history and extensions of the profiles that were found.
pub fn fill(found: &mut Found, data: &Path, key: Option<&Key>) {
    for (k, name) in &found.profiles {
        let marks = bookmarks(&data.join(k), key, name, &mut found.left);
        found.bookmarks.push((k.clone(), marks));
    }
    let (pages, mut unread) = history(data, &found.profiles);
    // Chromium leaves out the title of a tab with a very long address.
    fn name(items: &mut [Item], titles: &BTreeMap<&str, &str>) {
        for i in items {
            match i {
                Item::Tab { url, title, .. } if title.is_empty() => *title = titles.get(url.as_str()).map(|t| t.to_string()).unwrap_or_default(),
                Item::Tab { .. } => {}
                Item::Folder { children, .. } | Item::Split { children, .. } => name(children, titles),
            }
        }
    }
    let titles: BTreeMap<&str, &str> = pages.iter().flat_map(|p| &p.1).map(|p| (p.url.as_str(), p.title.as_str())).filter(|p| !p.1.is_empty()).collect();
    found.spaces.iter_mut().for_each(|s| [&mut s.pinned, &mut s.open].into_iter().for_each(|i| name(i, &titles)));
    found.history = pages;
    found.left.append(&mut unread);
    let mut all: Vec<Left> = Vec::new();
    for e in found.profiles.iter().flat_map(|p| extensions(&data.join(&p.0))) {
        if !all.contains(&e) {
            all.push(e);
        }
    }
    found.left.append(&mut all);
}

// ---------------------------------------------------------------- bookmarks

/// Each file with bookmarks, and the locked one that newer versions of Chromium write beside it or instead of it.
pub const BOOKMARKS: [(&str, &str); 2] = [("Bookmarks", "EncryptedBookmarks2"), ("AccountBookmarks", "EncryptedAccountBookmarks2")];

/// Whether the locked file was written well after the open one, which may not be kept up to date any more.
pub fn locked_is_newer(open: &Path, locked: &Path) -> bool {
    let at = |f: &Path| f.metadata().and_then(|m| m.modified()).ok();
    at(locked).is_some_and(|l| at(open).is_none_or(|o| l.duration_since(o).is_ok_and(|d| d.as_secs() > 60)))
}

/// Whether some of its bookmarks can only be read with the key. Ardia's folders have other names than Chrome's.
pub fn locks_bookmarks(data: &Path) -> bool {
    let folders = std::fs::read_dir(data).into_iter().flatten().flatten().map(|e| e.path());
    folders.filter(|f| f.is_dir()).any(|p| BOOKMARKS.iter().any(|(open, locked)| locked_is_newer(&p.join(open), &p.join(locked))))
}

/// The profile's bookmarks as a tree, this computer's and the signed-in account's. What one file doesn't give is in `left`.
pub fn bookmarks(profile: &Path, key: Option<&Key>, name: &str, left: &mut Vec<Left>) -> Vec<Item> {
    let mut out: Vec<Item> = Vec::new();
    for (file, locked) in BOOKMARKS {
        match in_file(profile, file, locked, key) {
            Ok((items, older)) => {
                out.extend(items);
                left.extend(older.map(|why| Left::new("other", format!("The newest bookmarks of the profile {name}"), format!("What came over is from an older file, because {why}"))));
            }
            Err(e) => left.push(Left::new("other", format!("Bookmarks of the profile {name}"), format!("Valerie couldn't read them: {e:#}"))),
        }
    }
    out
}

/// What's in one file, and why it's the older one.
fn in_file(profile: &Path, file: &str, locked: &str, key: Option<&Key>) -> Result<(Vec<Item>, Option<String>)> {
    let (path, mut out) = (profile.join(file), Vec::new());
    let (mut text, mut older) = (None, None);
    if locked_is_newer(&path, &profile.join(locked)) {
        let got = match key {
            Some(k) => std::fs::read(profile.join(locked)).map_err(Into::into).and_then(|t| k.open(&t, None)),
            None => Err(anyhow::anyhow!("the newer one is locked, and the permission to open it wasn't given")),
        };
        match got {
            Ok(t) => text = Some(t.into_bytes()),
            Err(e) if path.is_file() => older = Some(format!("{e:#}")),
            Err(e) => return Err(e),
        }
    }
    if text.is_none() && !path.is_file() {
        return Ok((out, None));
    }
    // Two profiles can have a bookmark with the same id, for one that was copied.
    let from = format!("{}:{file}", profile.file_name().unwrap_or_default().to_string_lossy());
    let json: Value = serde_json::from_slice(&text.map_or_else(|| std::fs::read(&path), Ok)?).with_context(|| format!("the file {file} is damaged"))?;
    // What's on the bookmarks bar comes first, as it is; the others stay in a folder with their name.
    for root in ["bookmark_bar", "other", "synced"] {
        let node = &json["roots"][root];
        let items = marks(&node["children"], &from, 0);
        if items.is_empty() {
            continue;
        }
        if root == "bookmark_bar" {
            out.extend(items);
        } else {
            let name = node["name"].as_str().filter(|n| !n.is_empty()).unwrap_or("Other Bookmarks").to_string();
            out.push(Item::Folder { id: format!("bookmark:{from}:{root}"), name, children: items });
        }
    }
    Ok((out, older))
}

fn marks(children: &Value, file: &str, depth: usize) -> Vec<Item> {
    if depth > 200 {
        return Vec::new();
    }
    let node = |n: &Value| {
        // The line that Vivaldi draws between bookmarks.
        if n["name"] == "---" && n["meta_info"]["Description"] == "separator" {
            return None;
        }
        let id = format!("bookmark:{file}:{}", n["guid"].as_str().or_else(|| n["id"].as_str())?);
        let name = n["name"].as_str().unwrap_or_default().to_string();
        match n["type"].as_str()? {
            "url" => Some(Item::Tab { id, url: n["url"].as_str().filter(|u| !u.is_empty())?.to_string(), title: name.clone(), name: (!name.is_empty()).then_some(name) }),
            "folder" => Some(Item::Folder { id, name: if name.is_empty() { "Folder".into() } else { name }, children: marks(&n["children"], file, depth + 1) }),
            _ => None,
        }
    };
    children.as_array().into_iter().flatten().filter_map(node).collect()
}

// ---------------------------------------------------------------- databases

/// A private copy of a database, gone when this is.
pub struct Copy(PathBuf);

impl Drop for Copy {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// Copies that were left when Valerie quit while it read them. Another Valerie may be reading right now, so only old ones go.
pub fn drop_old_copies() {
    let old = |e: &std::fs::DirEntry| e.metadata().and_then(|m| m.modified()).is_ok_and(|t| t.elapsed().is_ok_and(|age| age.as_secs() > 3600));
    for e in std::fs::read_dir(std::env::temp_dir()).into_iter().flatten().flatten() {
        if e.file_name().to_string_lossy().starts_with(COPY) && old(&e) {
            let _ = std::fs::remove_dir_all(e.path());
        }
    }
}

const COPY: &str = "valerie-import-copy-";

pub fn copy_of(db: &Path) -> Result<(Copy, rusqlite::Connection)> {
    let dir = std::env::temp_dir().join(format!("{COPY}{}", crate::crypt::hex(&crate::crypt::random::<12>())));
    let mut make = std::fs::DirBuilder::new();
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(&mut make, 0o700);
    make.create(&dir)?;
    let copy = Copy(dir);
    let name = db.file_name().context("no file name")?.to_string_lossy().into_owned();
    // What a running browser wrote last is beside it. The files have to be from the same moment, or they don't fit together.
    let files: Vec<(PathBuf, PathBuf)> = ["", "-wal", "-journal"].iter().map(|end| (db.with_file_name(format!("{name}{end}")), copy.0.join(format!("{name}{end}")))).collect();
    let state = || files.iter().map(|f| f.0.metadata().ok().map(|m| (m.len(), m.modified().ok()))).collect::<Vec<_>>();
    for again in 0..5 {
        if again > 0 {
            std::thread::sleep(std::time::Duration::from_millis(200));
        }
        let before = state();
        for ((from, to), there) in files.iter().zip(&before) {
            let _ = std::fs::remove_file(to);
            match std::fs::copy(from, to) {
                Err(e) if there.is_some() && e.kind() != std::io::ErrorKind::NotFound => return Err(e).with_context(|| format!("couldn't copy {name}")),
                Err(e) if from == db => return Err(e).with_context(|| format!("couldn't copy {name}")),
                _ => {}
            }
        }
        if state() == before {
            break;
        }
    }
    let c = rusqlite::Connection::open(copy.0.join(&name))?;
    Ok((copy, c))
}

/// Chromium counts microseconds from 1601.
fn unix(micros: i64) -> f64 {
    micros as f64 / 1e6 - 11_644_473_600.0
}

/// The pages of each of these profiles, and what couldn't be read.
pub fn history(user_data: &Path, profiles: &[(String, String)]) -> (Vec<(String, Vec<Visited>)>, Vec<Left>) {
    let (mut out, mut left) = (Vec::new(), Vec::new());
    for (folder, name) in profiles {
        let db = user_data.join(folder).join("History");
        if !db.is_file() {
            continue;
        }
        let read = || -> Result<Vec<Visited>> {
            let (_copy, c) = copy_of(&db)?;
            let mut q = c.prepare("SELECT url, COALESCE(title, ''), visit_count, last_visit_time FROM urls WHERE hidden = 0 AND url LIKE 'http%'")?;
            let rows = q.query_map([], |r| Ok(Visited { url: r.get(0)?, title: r.get(1)?, visits: r.get::<_, i64>(2)?.clamp(1, 1_000_000) as u32, last: unix(r.get(3)?).max(0.0) as u64 }))?;
            Ok(rows.collect::<rusqlite::Result<_>>()?)
        };
        match read() {
            Ok(pages) => out.push((folder.clone(), pages)),
            Err(e) => left.push(Left::new("other", format!("History of the profile {name}"), format!("Valerie couldn't read it: {e:#}"))),
        }
    }
    (out, left)
}

// ---------------------------------------------------------------- extensions

/// The profile's extensions, each with its page in the Chrome Web Store.
pub fn extensions(profile: &Path) -> Vec<Left> {
    let mut out = Vec::new();
    for e in std::fs::read_dir(profile.join("Extensions")).into_iter().flatten().flatten() {
        let id = e.file_name().to_string_lossy().into_owned();
        if id.len() != 32 || !id.chars().all(|c| c.is_ascii_lowercase()) {
            continue;
        }
        let mut versions: Vec<PathBuf> = std::fs::read_dir(e.path()).into_iter().flatten().flatten().map(|v| v.path()).filter(|p| p.join("manifest.json").is_file()).collect();
        versions.sort();
        let Some(dir) = versions.pop() else { continue };
        let json = |p: PathBuf| -> Value { std::fs::read_to_string(p).ok().and_then(|t| serde_json::from_str(t.trim_start_matches('\u{feff}')).ok()).unwrap_or_default() };
        let m = json(dir.join("manifest.json"));
        if m["theme"].is_object() {
            continue;
        }
        let mut name = m["name"].as_str().unwrap_or(&id).to_string();
        if let Some(key) = name.strip_prefix("__MSG_").and_then(|n| n.strip_suffix("__")) {
            let words = json(dir.join("_locales").join(m["default_locale"].as_str().unwrap_or("en")).join("messages.json"));
            let said = words.as_object().and_then(|w| w.iter().find(|(k, _)| k.eq_ignore_ascii_case(key))).and_then(|(_, v)| v["message"].as_str());
            name = said.unwrap_or(&id).to_string();
        }
        // One from another store has another id in Chrome's.
        let elsewhere = m["update_url"].as_str().is_some_and(|u| !u.contains("google.com"));
        let link = if elsewhere { store_search(&name) } else { format!("https://chromewebstore.google.com/detail/{id}") };
        let how = if elsewhere { "Look for it in" } else { "Add it again from" };
        let mut l = Left::new("extension", name, format!("Extensions can't be copied from another browser. {how} the Chrome Web Store"));
        l.link = Some(link);
        out.push(l);
    }
    out.sort_by_key(|l| l.what.to_lowercase());
    out
}

/// The Chrome Web Store's answers for the name of an extension.
pub fn store_search(name: &str) -> String {
    let words: String = url::form_urlencoded::byte_serialize(name.as_bytes()).collect::<String>().replace('+', "%20");
    format!("https://chromewebstore.google.com/search/{words}")
}

// ---------------------------------------------------------------- the key

/// What locks a browser's passwords and cookies. Never printed.
#[derive(Clone)]
pub struct Key([u8; 16]);

/// The system's own ciphers. `None`: it doesn't open.
#[cfg(target_os = "macos")]
pub mod cc {
    #[link(name = "System")]
    extern "C" {
        pub fn CCKeyDerivationPBKDF(algorithm: u32, password: *const u8, password_len: usize, salt: *const u8, salt_len: usize, prf: u32, rounds: u32, key: *mut u8, key_len: usize) -> i32;
        pub fn CCCrypt(op: u32, alg: u32, options: u32, key: *const u8, key_len: usize, iv: *const u8, input: *const u8, input_len: usize, out: *mut u8, out_len: usize, moved: *mut usize) -> i32;
        fn CC_SHA1(data: *const u8, len: u32, out: *mut u8) -> *mut u8;
        fn CCHmac(algorithm: u32, key: *const u8, key_len: usize, data: *const u8, data_len: usize, out: *mut u8);
    }

    pub const AES: u32 = 0;
    pub const DES3: u32 = 2;

    pub fn sha1(data: &[u8]) -> [u8; 20] {
        let mut out = [0; 20];
        unsafe { CC_SHA1(data.as_ptr(), data.len() as u32, out.as_mut_ptr()) };
        out
    }

    pub fn hmac_sha1(key: &[u8], data: &[u8]) -> [u8; 20] {
        let mut out = [0; 20];
        unsafe { CCHmac(0, key.as_ptr(), key.len(), data.as_ptr(), data.len(), out.as_mut_ptr()) };
        out
    }

    pub fn hmac_sha256(key: &[u8], data: &[u8]) -> [u8; 32] {
        let mut out = [0; 32];
        unsafe { CCHmac(2, key.as_ptr(), key.len(), data.as_ptr(), data.len(), out.as_mut_ptr()) };
        out
    }

    pub fn hmac_sha512(key: &[u8], data: &[u8]) -> [u8; 64] {
        let mut out = [0; 64];
        unsafe { CCHmac(4, key.as_ptr(), key.len(), data.as_ptr(), data.len(), out.as_mut_ptr()) };
        out
    }

    fn pbkdf2(hash: u32, secret: &[u8], salt: &[u8], rounds: u32) -> Option<[u8; 32]> {
        let mut key = [0u8; 32];
        let status = unsafe { CCKeyDerivationPBKDF(2, secret.as_ptr(), secret.len(), salt.as_ptr(), salt.len(), hash, rounds, key.as_mut_ptr(), key.len()) };
        (status == 0).then_some(key)
    }

    pub fn pbkdf2_sha256(secret: &[u8], salt: &[u8], rounds: u32) -> Option<[u8; 32]> {
        pbkdf2(3, secret, salt, rounds)
    }

    pub fn pbkdf2_sha512(secret: &[u8], salt: &[u8], rounds: u32) -> Option<[u8; 32]> {
        pbkdf2(5, secret, salt, rounds)
    }

    /// AES-256 in CBC mode without padding: `op` 0 locks, 1 opens.
    pub fn blocks(op: u32, key: &[u8; 32], iv: &[u8], data: &[u8]) -> Option<Vec<u8>> {
        if iv.len() != 16 || !data.len().is_multiple_of(16) {
            return None;
        }
        let (mut out, mut n) = (vec![0u8; data.len()], 0usize);
        let status = unsafe { CCCrypt(op, AES, 0, key.as_ptr(), key.len(), iv.as_ptr(), data.as_ptr(), data.len(), out.as_mut_ptr(), out.len(), &mut n) };
        (status == 0 && n == data.len()).then_some(out)
    }

    /// CBC mode with padding, which is checked here: some systems open a value with the wrong key or length without an error.
    pub fn open(algorithm: u32, key: &[u8], iv: &[u8], data: &[u8]) -> Option<Vec<u8>> {
        let (sizes, block) = if algorithm == DES3 { (&[24usize][..], 8) } else { (&[16, 24, 32][..], 16) };
        if !sizes.contains(&key.len()) || iv.len() != block || data.is_empty() || !data.len().is_multiple_of(block) {
            return None;
        }
        let (mut out, mut n) = (vec![0u8; data.len()], 0usize);
        let status = unsafe { CCCrypt(1, algorithm, 0, key.as_ptr(), key.len(), iv.as_ptr(), data.as_ptr(), data.len(), out.as_mut_ptr(), out.len(), &mut n) };
        let pad = usize::from(*out.last()?);
        if status != 0 || n != data.len() || !(1..=block).contains(&pad) || out[n - pad..].iter().any(|b| usize::from(*b) != pad) {
            return None;
        }
        out.truncate(n - pad);
        Some(out)
    }

    /// AES-256 in GCM mode, without looking at the tag: what's inside is JSON, which a wrong key doesn't give.
    pub fn open_gcm(key: &[u8], iv: &[u8], data: &[u8]) -> Option<Vec<u8>> {
        if key.len() != 32 || iv.len() != 12 {
            return None;
        }
        let blocks: Vec<u8> = (0..data.len().div_ceil(16) as u32).flat_map(|i| [iv, &(i + 2).to_be_bytes()].concat()).collect();
        let (mut stream, mut n) = (vec![0u8; blocks.len() + 16], 0usize);
        // Each block by itself (2: ECB).
        let status = unsafe { CCCrypt(0, AES, 2, key.as_ptr(), key.len(), std::ptr::null(), blocks.as_ptr(), blocks.len(), stream.as_mut_ptr(), stream.len(), &mut n) };
        (status == 0).then(|| data.iter().zip(stream).map(|(a, b)| a ^ b).collect())
    }
}

#[cfg(not(target_os = "macos"))]
pub mod cc {
    pub const AES: u32 = 0;
    pub const DES3: u32 = 2;
    pub fn sha1(_: &[u8]) -> [u8; 20] {
        [0; 20]
    }
    pub fn hmac_sha1(_: &[u8], _: &[u8]) -> [u8; 20] {
        [0; 20]
    }
    pub fn hmac_sha256(_: &[u8], _: &[u8]) -> [u8; 32] {
        [0; 32]
    }
    pub fn hmac_sha512(_: &[u8], _: &[u8]) -> [u8; 64] {
        [0; 64]
    }
    pub fn pbkdf2_sha256(_: &[u8], _: &[u8], _: u32) -> Option<[u8; 32]> {
        None
    }
    pub fn pbkdf2_sha512(_: &[u8], _: &[u8], _: u32) -> Option<[u8; 32]> {
        None
    }
    pub fn blocks(_: u32, _: &[u8; 32], _: &[u8], _: &[u8]) -> Option<Vec<u8>> {
        None
    }
    pub fn open(_: u32, _: &[u8], _: &[u8], _: &[u8]) -> Option<Vec<u8>> {
        None
    }
    pub fn open_gcm(_: &[u8], _: &[u8], _: &[u8]) -> Option<Vec<u8>> {
        None
    }
}

#[cfg(target_os = "macos")]
impl Key {
    /// From the browser's "Safe Storage" secret, the way Chromium does it on a Mac.
    pub fn new(secret: &str) -> Result<Self> {
        let mut key = [0u8; 16];
        let salt = b"saltysalt";
        // PBKDF2 (2) with HMAC-SHA1 (1).
        let status = unsafe { cc::CCKeyDerivationPBKDF(2, secret.as_ptr(), secret.len(), salt.as_ptr(), salt.len(), 1, 1003, key.as_mut_ptr(), key.len()) };
        if status != 0 {
            bail!("couldn't make the key ({status})");
        }
        Ok(Self(key))
    }

    /// AES-128 in CBC mode with padding.
    #[cfg(test)]
    fn close(&self, data: &[u8]) -> Result<Vec<u8>> {
        let (iv, mut out, mut n) = ([b' '; 16], vec![0u8; data.len() + 16], 0usize);
        let status = unsafe { cc::CCCrypt(0, 0, 1, self.0.as_ptr(), 16, iv.as_ptr(), data.as_ptr(), data.len(), out.as_mut_ptr(), out.len(), &mut n) };
        if status != 0 {
            bail!("it can't be locked with this key");
        }
        out.truncate(n);
        Ok(out)
    }
}

#[cfg(not(target_os = "macos"))]
impl Key {
    pub fn new(_: &str) -> Result<Self> {
        bail!("not on this system yet")
    }
    #[cfg(test)]
    fn close(&self, _: &[u8]) -> Result<Vec<u8>> {
        bail!("not on this system yet")
    }
}

impl Key {
    /// What other keys are made from.
    pub fn raw(&self) -> &[u8; 16] {
        &self.0
    }

    /// Opens one value. Cookies of newer versions start with a fingerprint of their site, which has to be the right one.
    fn open(&self, locked: &[u8], site: Option<&str>) -> Result<String> {
        let mut open = self.open_bytes(locked)?;
        if let Some(site) = site {
            if open.len() < 32 || open[..32] != Sha256::digest(site.as_bytes())[..] {
                bail!("it belongs to another site");
            }
            open.drain(..32);
        }
        String::from_utf8(open).ok().context("it isn't text")
    }

    pub fn open_bytes(&self, locked: &[u8]) -> Result<Vec<u8>> {
        let Some(data) = locked.strip_prefix(b"v10") else { bail!("it's locked in a way Valerie doesn't know") };
        cc::open(cc::AES, &self.0, &[b' '; 16], data).context("it can't be opened with this key")
    }

    #[cfg(test)]
    pub fn lock(&self, text: &str, site: Option<&str>) -> Vec<u8> {
        let mut data = site.map(|s| Sha256::digest(s.as_bytes()).to_vec()).unwrap_or_default();
        data.extend(text.as_bytes());
        self.lock_bytes(&data)
    }

    #[cfg(test)]
    pub fn lock_bytes(&self, data: &[u8]) -> Vec<u8> {
        [b"v10".to_vec(), self.close(data).unwrap()].concat()
    }
}

// ---------------------------------------------------------------- passwords

pub const NOT_OPENED: &str = "Its password couldn't be opened";

/// A saved login with its password. No Debug, so it can't end up in a log.
pub struct Password {
    pub origin: String,
    pub username: String,
    pub password: String,
    pub modified: u64,
}

#[derive(Default)]
pub struct Passwords {
    /// One for each site and username, the one changed last.
    pub all: Vec<Password>,
    pub left: Vec<Left>,
    /// Rows with a password that the file has.
    pub rows: usize,
    /// Rows that say the same as another one.
    pub repeated: usize,
}

impl Passwords {
    pub fn add(&mut self, new: Password, site: String) {
        match self.all.iter_mut().find(|p| p.origin == new.origin && p.username == new.username) {
            None => self.all.push(new),
            Some(have) => {
                if have.password == new.password {
                    self.repeated += 1;
                } else {
                    let why = if new.modified == 0 && have.modified == 0 { "It has two passwords for one username, and nothing says which is newer. The first one came over" } else { "It had two passwords for one username, so the one that was changed last came over" };
                    self.left.push(Left::new("login", site, why));
                }
                if new.modified > have.modified {
                    *have = new;
                }
            }
        }
    }
}

/// The saved logins of a profile. When only one of its files can be read, those still come.
pub fn passwords(profile: &Path, key: &Key) -> Result<Passwords> {
    let (mut out, mut notes, mut read, mut unread) = (Passwords::default(), 0, false, Vec::new());
    // Those of the signed-in account are in a file of their own.
    for (file, whose) in [("Login Data", "Passwords on this computer"), ("Login Data For Account", "Passwords in the browser's account")] {
        let db = profile.join(file);
        if !db.is_file() {
            continue;
        }
        match passwords_in(&db, key, &mut out) {
            Ok(n) => (notes, read) = (notes + n, true),
            Err(e) => unread.push((whose, e)),
        }
    }
    if !read && !unread.is_empty() {
        return Err(unread.remove(0).1);
    }
    out.left.extend(unread.into_iter().map(|(whose, e)| Left::new("other", whose, format!("Valerie couldn't read them: {e:#}"))));
    if notes > 0 {
        out.left.push(Left::new("other", if notes == 1 { "1 note on a password".into() } else { format!("{notes} notes on passwords") }, "Passwords in Valerie have no notes. Yours are still in the other browser"));
    }
    Ok(out)
}

/// Adds the logins of one file, and says how many notes are on them.
fn passwords_in(db: &Path, key: &Key, out: &mut Passwords) -> Result<usize> {
    let (_copy, c) = copy_of(db)?;
    let mut q = c.prepare("SELECT origin_url, signon_realm, COALESCE(username_value, ''), CAST(password_value AS BLOB), MAX(date_password_modified, date_created) FROM logins WHERE blacklisted_by_user = 0 AND length(password_value) > 0")?;
    let mut rows = q.query([])?;
    while let Some(r) = rows.next()? {
        out.rows += 1;
        let (url, realm, username, locked, at): (String, String, String, Vec<u8>, i64) = (r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?);
        let site = |u: &str| url::Url::parse(u).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_else(|| "a login".into());
        let Some(origin) = crate::passwords::origin_of(&url).or_else(|| crate::passwords::origin_of(&realm)) else {
            let app = realm.starts_with("android:");
            out.left.push(Left::new("login", site(&url), if app { "It's saved for an Android app, not a site" } else { "It has no site's address" }));
            continue;
        };
        let password = match key.open(&locked, None) {
            Ok(p) if !p.is_empty() => p,
            Ok(_) => {
                out.left.push(Left::new("login", site(&url), "Its password is empty"));
                continue;
            }
            Err(e) => {
                out.left.push(Left::new("login", site(&url), format!("{NOT_OPENED}: {e}")));
                continue;
            }
        };
        out.add(Password { origin, username, password, modified: unix(at).max(0.0) as u64 }, site(&url));
    }
    // Older versions have no such list.
    Ok(c.query_row("SELECT count(*) FROM password_notes WHERE length(value) > 0", [], |r| r.get::<_, i64>(0)).unwrap_or(0) as usize)
}

/// The saved logins of each profile that comes over: `places` says which profile a folder goes to. One profile that can't be
/// read or opened doesn't hold up the others. It fails (None: the key is wrong) only when nothing at all opens.
pub fn passwords_of_all(data: &Path, places: &BTreeMap<String, String>, key: &Key, now: f64) -> Result<Vec<(String, Passwords)>, Option<String>> {
    let (mut out, mut unread, mut shut) = (Vec::new(), None, false);
    for (folder, profile) in places {
        let got = passwords(&data.join(folder), key).unwrap_or_else(|e| {
            let left = vec![Left::new("other", format!("Passwords of the profile {profile}"), format!("Valerie couldn't read them: {e:#}"))];
            unread = Some(format!("Valerie couldn't read the saved passwords: {e:#}"));
            Passwords { left, ..Default::default() }
        });
        shut |= got.rows > 0 && got.left.iter().any(|l| l.why.starts_with(NOT_OPENED));
        out.push((profile.clone(), got));
    }
    let opened = out.iter().any(|(_, p)| !p.all.is_empty());
    if !opened && (shut || unread.is_some()) && !places.keys().any(|f| cookies(&data.join(f), key, now).is_ok_and(|(c, _)| !c.is_empty())) {
        return Err(if shut { None } else { unread });
    }
    Ok(out)
}

// ---------------------------------------------------------------- cookies

/// The cookies that are still good, and how many couldn't be opened.
pub fn cookies(profile: &Path, key: &Key, now: f64) -> Result<(Vec<Cookie>, usize)> {
    let db = [profile.join("Network/Cookies"), profile.join("Cookies")].into_iter().find(|p| p.is_file());
    let Some(db) = db else { return Ok((Vec::new(), 0)) };
    let (_copy, c) = copy_of(&db)?;
    let version: i64 = c.query_row("SELECT value FROM meta WHERE key = 'version'", [], |r| r.get::<_, String>(0)).ok().and_then(|v| v.parse().ok()).unwrap_or(0);
    // Cookies kept apart for one site inside another (top_frame_site_key) aren't sign-ins to a site itself.
    let mut q = c.prepare(
        "SELECT host_key, name, value, CAST(encrypted_value AS BLOB), path, CASE WHEN has_expires THEN expires_utc ELSE 0 END, is_secure, is_httponly, samesite FROM cookies \
         WHERE top_frame_site_key = ''",
    )?;
    let (mut out, mut bad) = (Vec::new(), 0);
    let mut rows = q.query([])?;
    while let Some(r) = rows.next()? {
        let domain: String = r.get(0)?;
        let (plain, locked): (String, Vec<u8>) = (r.get(2)?, r.get(3)?);
        let value = if locked.is_empty() { Ok(plain) } else { key.open(&locked, (version >= 24).then_some(domain.as_str())) };
        let Ok(value) = value else {
            bad += 1;
            continue;
        };
        let ends: i64 = r.get(5)?;
        let expires = if ends == 0 { 0.0 } else { unix(ends) };
        if ends != 0 && expires <= now {
            continue;
        }
        let same_site = match r.get::<_, i64>(8)? {
            0 => "none",
            1 => "lax",
            2 => "strict",
            _ => "",
        };
        out.push(Cookie { domain, name: r.get(1)?, path: r.get(4)?, value, expires, secure: r.get(6)?, http_only: r.get(7)?, same_site: same_site.into() });
    }
    Ok((out, bad))
}

#[cfg(test)]
#[path = "moving_chromium_tests.rs"]
mod tests;
