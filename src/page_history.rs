//! Each tab's back and forward list with scroll positions, kept so a tab that slept, was closed or waited
//! for Valerie to start again comes back where you were (tabs.keep_back_history). WebKit writes and reads what's inside.

use crate::command::TabId;
use std::path::{Path, PathBuf};

/// A page that keeps more than this in its history (pictures in its address, say) isn't worth the disk.
const MOST: usize = 5_000_000;

fn dir() -> PathBuf {
    crate::config::data_dir().join("tab-history")
}

pub fn keep(tab: TabId, url: &str, history: &[u8]) {
    if let Err(e) = keep_in(&dir(), tab, url, history) {
        crate::log::line("state", format!("couldn't keep tab {tab}'s back history: {e}"));
    }
}

/// What was kept for a tab, if it was at this address then: one that has been sent elsewhere since starts afresh.
pub fn kept(tab: TabId, url: &str) -> Option<Vec<u8>> {
    kept_in(&dir(), tab, url)
}

/// Lets go of every tab's history except these.
pub fn only(tabs: &std::collections::HashSet<TabId>) {
    forget_in(&dir(), |tab, _| !tabs.contains(&tab));
}

/// Lets go of every history that a site is in.
pub fn forget_site(site: &str) {
    forget_in(&dir(), |_, text| !site.is_empty() && text.windows(site.len()).any(|w| w.eq_ignore_ascii_case(site.as_bytes())));
}

pub fn forget_all() {
    let _ = std::fs::remove_dir_all(dir());
}

fn keep_in(dir: &Path, tab: TabId, url: &str, history: &[u8]) -> std::io::Result<()> {
    let file = dir.join(tab.to_string());
    if history.len() > MOST {
        return match std::fs::remove_file(file) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
            _ => Ok(()),
        };
    }
    std::fs::create_dir_all(dir)?;
    #[cfg(unix)]
    std::fs::set_permissions(dir, std::os::unix::fs::PermissionsExt::from_mode(0o700))?;
    let tmp = dir.join(format!("{tab}.new"));
    std::fs::write(&tmp, [url.as_bytes(), b"\n", history].concat())?;
    std::fs::rename(tmp, file)
}

fn kept_in(dir: &Path, tab: TabId, url: &str) -> Option<Vec<u8>> {
    let mut text = std::fs::read(dir.join(tab.to_string())).ok()?;
    let end = text.iter().position(|b| *b == b'\n')?;
    (&text[..end] == url.as_bytes()).then(|| text.split_off(end + 1)).filter(|h| !h.is_empty())
}

fn forget_in(dir: &Path, goes: impl Fn(TabId, &[u8]) -> bool) {
    for f in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let name = f.file_name().to_string_lossy().into_owned();
        // A name that isn't a tab's is a write that was cut off.
        if name.parse::<TabId>().map_or(true, |tab| goes(tab, &std::fs::read(f.path()).unwrap_or_default())) {
            let _ = std::fs::remove_file(f.path());
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn a_tabs_history_comes_back_only_for_the_address_it_was_kept_at() {
        let dir = std::env::temp_dir().join(format!("valerie-tabs-{}", crate::crypt::hex(&crate::crypt::random::<6>())));
        super::keep_in(&dir, 7, "https://a.example/x", b"one\ntwo https://A.example/").unwrap();
        super::keep_in(&dir, 8, "https://b.example/", b"three").unwrap();
        assert_eq!(super::kept_in(&dir, 7, "https://a.example/x").unwrap(), b"one\ntwo https://A.example/");
        assert!(super::kept_in(&dir, 7, "https://a.example/").is_none() && super::kept_in(&dir, 9, "https://a.example/x").is_none());
        std::fs::write(dir.join("9.new"), "cut off").unwrap();
        super::forget_in(&dir, |t, _| t == 8);
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 1);
        super::keep_in(&dir, 7, "https://a.example/x", &vec![0; super::MOST + 1]).unwrap();
        assert!(super::kept_in(&dir, 7, "https://a.example/x").is_none());
        std::fs::remove_dir_all(dir).unwrap();
    }
}
//! Each tab's back and forward list with scroll positions, kept so a tab that slept, was closed or waited
//! for Valerie to start again comes back where you were (tabs.keep_back_history). WebKit writes and reads what's inside.

use crate::command::TabId;
use std::path::{Path, PathBuf};

/// A page that keeps more than this in its history (pictures in its address, say) isn't worth the disk.
const MOST: usize = 5_000_000;

fn dir() -> PathBuf {
    crate::config::data_dir().join("tab-history")
}

pub fn keep(tab: TabId, url: &str, history: &[u8]) {
    if let Err(e) = keep_in(&dir(), tab, url, history) {
        crate::log::line("state", format!("couldn't keep tab {tab}'s back history: {e}"));
    }
}

/// What was kept for a tab, if it was at this address then: one that has been sent elsewhere since starts afresh.
pub fn kept(tab: TabId, url: &str) -> Option<Vec<u8>> {
    kept_in(&dir(), tab, url)
}

/// Lets go of every tab's history except these.
pub fn only(tabs: &std::collections::HashSet<TabId>) {
    forget_in(&dir(), |tab, _| !tabs.contains(&tab));
}

/// Lets go of every history that a site is in.
pub fn forget_site(site: &str) {
    forget_in(&dir(), |_, text| !site.is_empty() && text.windows(site.len()).any(|w| w.eq_ignore_ascii_case(site.as_bytes())));
}

pub fn forget_all() {
    let _ = std::fs::remove_dir_all(dir());
}

fn keep_in(dir: &Path, tab: TabId, url: &str, history: &[u8]) -> std::io::Result<()> {
    let file = dir.join(tab.to_string());
    if history.len() > MOST {
        return match std::fs::remove_file(file) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e),
            _ => Ok(()),
        };
    }
    std::fs::create_dir_all(dir)?;
    #[cfg(unix)]
    std::fs::set_permissions(dir, std::os::unix::fs::PermissionsExt::from_mode(0o700))?;
    let tmp = dir.join(format!("{tab}.new"));
    std::fs::write(&tmp, [url.as_bytes(), b"\n", history].concat())?;
    std::fs::rename(tmp, file)
}

fn kept_in(dir: &Path, tab: TabId, url: &str) -> Option<Vec<u8>> {
    let mut text = std::fs::read(dir.join(tab.to_string())).ok()?;
    let end = text.iter().position(|b| *b == b'\n')?;
    (&text[..end] == url.as_bytes()).then(|| text.split_off(end + 1)).filter(|h| !h.is_empty())
}

fn forget_in(dir: &Path, goes: impl Fn(TabId, &[u8]) -> bool) {
    for f in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let name = f.file_name().to_string_lossy().into_owned();
        // A name that isn't a tab's is a write that was cut off.
        if name.parse::<TabId>().map_or(true, |tab| goes(tab, &std::fs::read(f.path()).unwrap_or_default())) {
            let _ = std::fs::remove_file(f.path());
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn a_tabs_history_comes_back_only_for_the_address_it_was_kept_at() {
        let dir = std::env::temp_dir().join(format!("valerie-tabs-{}", crate::crypt::hex(&crate::crypt::random::<6>())));
        super::keep_in(&dir, 7, "https://a.example/x", b"one\ntwo https://A.example/").unwrap();
        super::keep_in(&dir, 8, "https://b.example/", b"three").unwrap();
        assert_eq!(super::kept_in(&dir, 7, "https://a.example/x").unwrap(), b"one\ntwo https://A.example/");
        assert!(super::kept_in(&dir, 7, "https://a.example/").is_none() && super::kept_in(&dir, 9, "https://a.example/x").is_none());
        std::fs::write(dir.join("9.new"), "cut off").unwrap();
        super::forget_in(&dir, |t, _| t == 8);
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 1);
        super::keep_in(&dir, 7, "https://a.example/x", &vec![0; super::MOST + 1]).unwrap();
        assert!(super::kept_in(&dir, 7, "https://a.example/x").is_none());
        std::fs::remove_dir_all(dir).unwrap();
    }
}
