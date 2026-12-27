//! The extensions that Chromium's pages run: the unpacked ones from the extensions folder, as Chrome wants them. Chromium
//! reads its extensions when it starts, so a new one waits for Valerie's next start.
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};

#[derive(Debug, Clone, PartialEq)]
pub struct Extension {
    /// Its folder's name, as everywhere in Valerie.
    pub name: String,
    pub dir: PathBuf,
}

struct Running {
    name: String,
    dir: PathBuf,
    /// Chrome's id for it: the store's own for one from the store, so its desktop app knows it.
    id: String,
}

static WANTED: Mutex<Vec<Extension>> = Mutex::new(Vec::new());
static RUNNING: OnceLock<Vec<Running>> = OnceLock::new();

/// What should run, each time that changes. Copies are made ready now, so that Chromium's start doesn't wait for them.
pub fn want(all: Vec<Extension>) {
    let Ok(mut w) = WANTED.lock() else { return };
    if *w == all {
        return;
    }
    *w = all.clone();
    drop(w);
    if !all.is_empty() && crate::chromium::installed().is_some() {
        std::thread::spawn(move || {
            for e in all {
                if let Err(why) = crate::chrome_store::fetch_key(&e.dir).and_then(|_| ready(&e)) {
                    crate::log::line("extensions", format!("{} isn't ready for Chromium: {why:#}", e.name));
                }
            }
        });
    }
}

pub fn any() -> bool {
    WANTED.lock().is_ok_and(|w| !w.is_empty())
}

/// Their ids and folders for Chromium, which is starting now.
pub fn start() -> Value {
    let wanted = WANTED.lock().map(|w| w.clone()).unwrap_or_default();
    let all = RUNNING.get_or_init(|| {
        let one = |e: &Extension| match ready(e) {
            Ok((dir, id)) => Some(Running { name: e.name.clone(), dir, id }),
            Err(why) => {
                crate::log::line("extensions", format!("{} doesn't run in Chromium this time: {why:#}", e.name));
                None
            }
        };
        wanted.iter().filter_map(one).collect()
    });
    all.iter().map(|r| serde_json::json!({ "id": r.id, "folder": r.dir })).collect()
}

/// Chrome's id for an extension that runs in Chromium.
pub fn id(name: &str) -> Option<&'static str> {
    RUNNING.get()?.iter().find(|r| r.name == name).map(|r| r.id.as_str())
}

/// Whether Chromium runs without what's wanted by now, or still has something that's not.
pub fn needs_restart() -> bool {
    let Some(r) = RUNNING.get() else { return false };
    WANTED.lock().is_ok_and(|w| w.len() != r.len() || w.iter().any(|e| !r.iter().any(|r| r.name == e.name)))
}

pub fn options_url(name: &str) -> Option<String> {
    let r = RUNNING.get()?.iter().find(|r| r.name == name)?;
    let m = manifest(&r.dir).ok()?;
    let page = m["options_ui"]["page"].as_str().or(m["options_page"].as_str())?;
    Some(format!("chrome-extension://{}/{}", r.id, page.trim_start_matches('/')))
}

/// The folder name of the extension that an address in Chromium belongs to.
pub fn of(url: &str) -> Option<String> {
    let id = url.strip_prefix("chrome-extension://")?.split('/').next()?;
    RUNNING.get()?.iter().find(|r| r.id == id).map(|r| r.name.clone())
}

/// The page it shows in new tabs, if it has one.
pub fn new_tab_url(name: &str) -> Option<String> {
    let (dir, id) = match RUNNING.get() {
        Some(all) => all.iter().find(|r| r.name == name).map(|r| (r.dir.clone(), r.id.clone()))?,
        // Chromium starts with the first page, which may be this one.
        None if crate::chromium::installed().is_some() && !crate::chromium_view::running() => ready(WANTED.lock().ok()?.iter().find(|e| e.name == name)?).ok()?,
        None => return None,
    };
    let m = manifest(&dir).ok()?;
    Some(format!("chrome-extension://{id}/{}", m["chrome_url_overrides"]["newtab"].as_str()?.trim_start_matches('/')))
}

/// What to open for a page that Chromium wanted to show itself: its own settings stand for an extension's options.
pub fn page(url: &str) -> Option<String> {
    if !url.starts_with("chrome://") {
        return Some(url.to_string());
    }
    let id = url.split_once("options=")?.1.split('&').next()?;
    options_url(&RUNNING.get()?.iter().find(|r| r.id == id)?.name)
}

fn manifest(dir: &Path) -> anyhow::Result<Value> {
    Ok(serde_json::from_str(std::fs::read_to_string(dir.join("manifest.json"))?.trim_start_matches('\u{feff}'))?)
}

/// An extension's folder for Chromium, and its id.
fn ready(e: &Extension) -> anyhow::Result<(PathBuf, String)> {
    let dir = crate::chrome_store::chromium_copy(&e.dir, &crate::chromium::folder().join("extensions"))?;
    anyhow::ensure!(!dir.to_string_lossy().contains(','), "its folder's path has a comma, which Chromium takes for the end of it");
    let id = match manifest(&dir)?["key"].as_str() {
        Some(k) => id_of(&crate::mcp::unbase64(k).unwrap_or_default()),
        None => id_of(dir.canonicalize()?.to_string_lossy().as_bytes()),
    };
    Ok((dir, id))
}

/// Chrome's id: the first half of a SHA-256, in the letters a to p.
pub fn id_of(key: &[u8]) -> String {
    Sha256::digest(key).iter().take(16).flat_map(|b| [b >> 4, b & 15]).map(|n| (b'a' + n) as char).collect()
}

#[cfg(test)]
mod tests {
    #[test]
    fn ids_are_the_ones_chrome_gives() {
        // SHA-256 of nothing is e3b0c44298fc1c149afbf4c8996fb924…
        assert_eq!(super::id_of(b""), "odlameecjipmbmbejkplpemijjgpljce");
        assert_eq!(super::page("https://a.test/x").as_deref(), Some("https://a.test/x"));
        assert_eq!(super::page("chrome://settings"), None);
    }
}
