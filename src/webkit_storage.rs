//! What sites keep in WebKit's localStorage, read from its files so that it can come along to Chromium. Many sites keep the
//! sign-in there and not in a cookie. WebKit has no way to ask for it without opening each site.
//!
//! A profile's data store is `~/Library/WebKit/<app>/WebsiteDataStore/<id>/Origins/<hash>/<hash>/`: a file `origin` with the
//! site in the address bar and the site whose data it is, and `LocalStorage/localstorage.sqlite3`.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, SystemTime};

/// Chromium keeps 10 MB for a site, in letters of two bytes.
const MOST_LETTERS: usize = 4_500_000;

struct Found {
    /// When a site was last added to the profile, as far as this knows.
    as_of: Option<SystemTime>,
    /// Each site's folder, by origin.
    sites: HashMap<String, PathBuf>,
}

type Slot = Arc<OnceLock<Found>>;
static FOUND: Mutex<Option<HashMap<String, Slot>>> = Mutex::new(None);
/// Origins that came along, by profile.
static BROUGHT: Mutex<Option<HashMap<String, HashSet<String>>>> = Mutex::new(None);

/// Where the text that starts at `at` ends, and the text: its length, whether its letters take one byte, and the letters.
fn text(b: &[u8], at: &mut usize) -> Option<String> {
    let n = u32::from_le_bytes(b.get(*at..*at + 4)?.try_into().ok()?) as usize;
    let narrow = *b.get(*at + 4)? == 1;
    let from = *at + 5;
    let to = from.checked_add(if narrow { n } else { n.checked_mul(2)? })?;
    let letters = b.get(from..to)?;
    *at = to;
    if narrow {
        return Some(letters.iter().map(|c| *c as char).collect());
    }
    String::from_utf16(&letters.chunks_exact(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect::<Vec<_>>()).ok()
}

fn origin(b: &[u8], at: &mut usize) -> Option<String> {
    let (scheme, host) = (text(b, at)?, text(b, at)?);
    let has_port = *b.get(*at)? == 1;
    *at += 1;
    let port = if has_port {
        let p = u16::from_le_bytes(b.get(*at..*at + 2)?.try_into().ok()?);
        *at += 2;
        format!(":{p}")
    } else {
        String::new()
    };
    Some(format!("{scheme}://{host}{port}"))
}

/// The site an `origin` file is about, if its data is its own and not a frame's inside another site.
fn own_origin(b: &[u8]) -> Option<String> {
    let mut at = 0;
    let (top, whose) = (origin(b, &mut at)?, origin(b, &mut at)?);
    (top == whose && top.starts_with("http")).then_some(top)
}

fn look(origins: &Path) -> Found {
    let folders = |p: &Path| std::fs::read_dir(p).into_iter().flatten().flatten().map(|e| e.path()).collect::<Vec<_>>();
    let as_of = changed(origins);
    // A site's own data is in the folder of the same name; the others there are frames'.
    let own = |top: PathBuf| Some(top.join(top.file_name()?));
    let site = |d: PathBuf| Some((own_origin(&std::fs::read(d.join("origin")).ok()?)?, d));
    Found { as_of, sites: folders(origins).into_iter().filter_map(own).filter_map(site).collect() }
}

fn changed(origins: &Path) -> Option<SystemTime> {
    std::fs::metadata(origins).and_then(|m| m.modified()).ok()
}

fn store(profile: &str) -> Option<PathBuf> {
    let id = crate::platform::profile_id(profile).iter().map(|b| format!("{b:02x}")).collect::<String>();
    let id = format!("{}-{}-{}-{}-{}", &id[..8], &id[8..12], &id[12..16], &id[16..20], &id[20..]);
    Some(dirs::home_dir()?.join("Library/WebKit").join(crate::extensions::webkit_folder()?).join("WebsiteDataStore").join(id).join("Origins"))
}

/// Starts looking through a profile's sites, so that the answer is there when it's needed.
pub fn prepare(profile: &str) {
    let Some(origins) = store(profile) else { return };
    let slot = slot(profile, &origins);
    std::thread::spawn(move || {
        slot.get_or_init(|| look(&origins));
    });
}

fn slot(profile: &str, origins: &Path) -> Slot {
    let mut all = FOUND.lock().unwrap_or_else(|e| e.into_inner());
    let slot = all.get_or_insert_default().entry(profile.to_string()).or_default();
    // Sites that were opened in WebKit since then are missing.
    if slot.get().is_some_and(|f| f.as_of != changed(origins)) {
        *slot = Slot::default();
    }
    slot.clone()
}

/// "https://example.com" of an address, the way WebKit writes it down.
pub fn origin_of(url: &str) -> Option<String> {
    let u = url::Url::parse(url).ok().filter(|u| matches!(u.scheme(), "http" | "https"))?;
    let port = u.port().map(|p| format!(":{p}")).unwrap_or_default();
    Some(format!("{}://{}{port}", u.scheme(), u.host_str()?))
}

fn mark(profile: &str) -> PathBuf {
    crate::chromium::profiles().join(crate::chromium::profile_folder(profile)).join("valerie-brought-storage")
}

fn with_brought<T>(profile: &str, f: impl FnOnce(&mut HashSet<String>) -> T) -> Option<T> {
    let mut all = BROUGHT.lock().ok()?;
    let read = || std::fs::read_to_string(mark(profile)).unwrap_or_default().lines().map(str::to_string).collect();
    Some(f(all.get_or_insert_default().entry(profile.to_string()).or_insert_with(read)))
}

/// Notes that a site opened in Chromium, so that WebKit's storage never comes along a second time: what the site clears when
/// you sign out has to stay gone.
pub fn opened(profile: &str, origin: &str) {
    if with_brought(profile, |b| b.insert(origin.to_string())) != Some(true) {
        return;
    }
    let file = mark(profile);
    let kept = file.parent().map_or(Ok(()), std::fs::create_dir_all).and_then(|_| {
        use std::io::Write;
        writeln!(std::fs::OpenOptions::new().create(true).append(true).open(&file)?, "{origin}")
    });
    if let Err(e) = kept {
        crate::log::line("chromium", format!("couldn't note that a site's storage came along: {e}"));
    }
}

/// The script that puts a site's storage in place before its page starts, and how many things are in it. None when the site was
/// open in Chromium before, or keeps nothing in WebKit.
pub fn script_for(profile: &str, origin: &str) -> Option<(String, usize)> {
    if with_brought(profile, |b| b.contains(origin)) != Some(false) {
        return None;
    }
    let origins = store(profile)?;
    let file = slot(profile, &origins).get_or_init(|| look(&origins)).sites.get(origin)?.join("LocalStorage/localstorage.sqlite3");
    if !file.is_file() {
        return None;
    }
    match items(&file) {
        Ok(all) if all.is_empty() => None,
        Ok(all) => Some((script(origin, &all), all.len())),
        Err(e) => {
            crate::log::line("chromium", format!("couldn't read what a site keeps in WebKit: {e}"));
            None
        }
    }
}

fn items(file: &Path) -> rusqlite::Result<Vec<(String, String)>> {
    let db = rusqlite::Connection::open_with_flags(file, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    db.busy_timeout(Duration::from_millis(100))?;
    let mut rows = db.prepare("SELECT key, value FROM ItemTable")?;
    let all = rows.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, Vec<u8>>(1)?)))?;
    let mut letters = 0;
    let mut out = Vec::new();
    for (key, value) in all.flatten() {
        let units: Vec<u16> = value.chunks_exact(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect();
        letters += units.len() + key.len();
        // Half a site's storage could be worse than none.
        if letters > MOST_LETTERS {
            return Ok(vec![]);
        }
        if let Ok(v) = String::from_utf16(&units) {
            out.push((key, v));
        }
    }
    Ok(out)
}

/// It only works for a minute: a site that empties its storage when you sign out would otherwise get the old login back.
fn script(origin: &str, items: &[(String, String)]) -> String {
    let until = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default().as_millis() + 60_000;
    format!(
        "(() => {{ try {{ if (location.origin !== {} || Date.now() > {until} || localStorage.length) return; for (const [k, v] of {}) localStorage.setItem(k, v); }} catch (_) {{}} }})();",
        serde_json::json!(origin),
        serde_json::json!(items)
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn origin_file(parts: &[(&str, &str, Option<u16>)]) -> Vec<u8> {
        let mut b = Vec::new();
        for (scheme, host, port) in parts {
            for t in [scheme, host] {
                b.extend((t.len() as u32).to_le_bytes());
                b.push(1);
                b.extend(t.bytes());
            }
            b.push(port.is_some() as u8);
            b.extend(port.map(u16::to_le_bytes).into_iter().flatten());
        }
        b
    }

    #[test]
    fn reads_whose_storage_it_is() {
        let own = origin_file(&[("http", "127.0.0.1", Some(9462)), ("http", "127.0.0.1", Some(9462))]);
        assert_eq!(own_origin(&own).as_deref(), Some("http://127.0.0.1:9462"));
        assert_eq!(own_origin(&origin_file(&[("https", "example.com", None), ("https", "example.com", None)])).as_deref(), Some("https://example.com"));
        assert_eq!(own_origin(&origin_file(&[("https", "news.example", None), ("https", "ads.example", None)])), None);
        assert_eq!(own_origin(&own[..20]), None);
        assert_eq!(own_origin(&[255; 40]), None);
        assert_eq!(origin_of("https://Example.com:443/a?b#c").as_deref(), Some("https://example.com"));
        assert_eq!(origin_of("http://localhost:3000/").as_deref(), Some("http://localhost:3000"));
        assert_eq!(origin_of("valerie://page/start"), None);
    }

    #[test]
    fn finds_and_reads_a_sites_storage() {
        let dir = std::env::temp_dir().join(format!("valerie-webkit-storage-{}", std::process::id()));
        let site = dir.join("abc/abc");
        std::fs::create_dir_all(site.join("LocalStorage")).unwrap();
        std::fs::write(site.join("origin"), origin_file(&[("https", "example.com", None), ("https", "example.com", None)])).unwrap();
        let db = rusqlite::Connection::open(site.join("LocalStorage/localstorage.sqlite3")).unwrap();
        db.execute_batch("PRAGMA journal_mode=WAL; CREATE TABLE ItemTable (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB NOT NULL ON CONFLICT FAIL);").unwrap();
        let wide = |s: &str| s.encode_utf16().flat_map(u16::to_le_bytes).collect::<Vec<u8>>();
        db.execute("INSERT INTO ItemTable VALUES ('token', ?1), ('name', ?2)", rusqlite::params![wide("a\"</script>b"), wide("Zoë 🐑")]).unwrap();
        // WebKit still has it open.
        let found = look(&dir);
        let all = items(&found.sites["https://example.com"].join("LocalStorage/localstorage.sqlite3")).unwrap();
        assert_eq!(all, [("token".to_string(), "a\"</script>b".to_string()), ("name".into(), "Zoë 🐑".into())]);
        assert!(script("https://example.com", &all).contains(r#"[["token","a\"</script>b"],["name","Zoë 🐑"]]"#));
        drop(db);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
