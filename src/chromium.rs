//! Chromium for the sites you choose: an optional download (built from chromium/, by scripts/build-chromium.sh), loaded
//! the first time a page needs it. This file finds, installs and removes it, and picks the engine for an address;
//! `chromium_view.rs` shows its pages. Without the download nothing here runs.
use anyhow::{bail, Context, Result};
use serde::Deserialize;
use std::path::{Path, PathBuf};
use std::sync::RwLock;

/// The download this version of Valerie takes, pinned by its hash. scripts/release-chromium.sh writes it.
const RELEASE: &str = include_str!("../chromium/release.json");

/// Only what Valerie's own certificate signed: Developer ID, team 69JL3L3WVB.
const SIGNED_BY_US: &str = r#"=anchor apple generic and identifier "dev.valerie.browser.chromium" and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "69JL3L3WVB""#;

const APP: &str = "Valerie Chromium.app";

/// Films and music that play only with Google's Widevine, which this Chromium doesn't have (WebKit has Apple's). When every
/// site opens in Chromium, these stay in WebKit unless `sites:` says otherwise.
const PROTECTED: &[&str] = &[
    "netflix.com", "disneyplus.com", "hulu.com", "max.com", "hbomax.com", "primevideo.com", "tv.apple.com", "music.apple.com", "paramountplus.com",
    "peacocktv.com", "open.spotify.com", "music.amazon.com", "crunchyroll.com", "espn.com", "tidal.com",
];

#[derive(Debug, Clone, Deserialize)]
pub struct Release {
    pub version: String,
    pub url: String,
    pub sha256: String,
    pub bytes: u64,
}

impl Release {
    pub fn megabytes(&self) -> u64 {
        self.bytes.div_ceil(1_000_000)
    }
}

/// The download to offer; None while none has been published for this version.
pub fn release() -> Option<Release> {
    // A test copy can try a build of its own.
    let own = crate::update::is_test_instance().then(|| std::env::var("VALERIE_CHROMIUM_RELEASE").ok()).flatten().and_then(|p| std::fs::read_to_string(p).ok());
    serde_json::from_str::<Release>(own.as_deref().unwrap_or(RELEASE)).ok().filter(|r| !r.url.is_empty())
}

/// Whether this computer can run it (it's built for Apple silicon).
pub fn supported() -> bool {
    cfg!(all(target_os = "macos", target_arch = "aarch64"))
}

pub fn folder() -> PathBuf {
    crate::config::data_dir().join("chromium")
}

/// Its cookies and site data: a folder for each profile.
pub fn profiles() -> PathBuf {
    folder().join("profiles")
}

pub fn profile_folder(profile: &str) -> String {
    crate::platform::profile_id(profile).iter().map(|b| format!("{b:02x}")).collect()
}

/// In a profile's folder once WebKit's logins came along (`pages.engine: chromium`), so they do that once.
fn logins_mark(profile: &str) -> PathBuf {
    profiles().join(profile_folder(profile)).join("valerie-brought-logins")
}

pub fn has_logins(profile: &str) -> bool {
    logins_mark(profile).exists()
}

pub fn keep_logins(profile: &str) {
    let mark = logins_mark(profile);
    if let Err(e) = mark.parent().map_or(Ok(()), std::fs::create_dir_all).and_then(|_| std::fs::write(&mark, "")) {
        crate::log::line("chromium", format!("couldn't note that the logins came along: {e}"));
    }
}

/// The version that's installed and its app, looked up once and again after a change.
static INSTALLED: RwLock<Option<Option<(String, PathBuf)>>> = RwLock::new(None);

pub fn installed() -> Option<(String, PathBuf)> {
    if !supported() {
        return None;
    }
    if let Some(known) = INSTALLED.read().ok().and_then(|i| i.clone()) {
        return known;
    }
    let found = newest(&folder().join("app"));
    if let Ok(mut i) = INSTALLED.write() {
        *i = Some(found.clone());
    }
    found
}

fn look_again() {
    if let Ok(mut i) = INSTALLED.write() {
        *i = None;
    }
}

/// Google Chrome's user agent, for a site set to `user_agent: chrome`: the engine's own version, as in its real one.
pub fn chrome_agent() -> Option<String> {
    installed().map(|(v, _)| agent_of(&v))
}

fn agent_of(version: &str) -> String {
    let major = version.split('.').next().unwrap_or(version);
    format!("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/{major}.0.0.0 Safari/537.36")
}

/// What DevTools needs to send a user agent. Chrome also names itself in the Sec-CH-UA headers, so those have to agree.
pub fn agent_override(agent: &str) -> serde_json::Value {
    let mut all = serde_json::json!({ "userAgent": agent });
    if let Some((version, _)) = installed().filter(|(v, _)| agent == agent_of(v)) {
        all["userAgentMetadata"] = chrome_names(&version, crate::platform::os_version().split(' ').find(|w| w.starts_with(|c: char| c.is_ascii_digit())).unwrap_or("15.0.0"));
    }
    all
}

fn chrome_names(version: &str, system: &str) -> serde_json::Value {
    let major = version.split('.').next().unwrap_or(version);
    let names = |v: &str| serde_json::json!([{ "brand": "Google Chrome", "version": v }, { "brand": "Chromium", "version": v }, { "brand": "Not:A-Brand", "version": if v == major { "8" } else { "8.0.0.0" } }]);
    serde_json::json!({
        "brands": names(major), "fullVersionList": names(&format!("{major}.0.0.0")), "platform": "macOS", "platformVersion": system,
        "architecture": "arm", "bitness": "64", "model": "", "mobile": false,
    })
}

/// The newest version in a folder that holds one folder per version.
fn newest(at: &Path) -> Option<(String, PathBuf)> {
    let mut all: Vec<(String, PathBuf)> = std::fs::read_dir(at)
        .ok()?
        .flatten()
        .map(|e| (e.file_name().to_string_lossy().into_owned(), e.path().join(APP)))
        .filter(|(v, app)| v.starts_with(|c: char| c.is_ascii_digit()) && app.join("Contents/Frameworks/libvalerie_chromium.dylib").exists())
        .collect();
    all.sort_by(|(a, _), (b, _)| if crate::update::newer(a, b) { std::cmp::Ordering::Less } else { std::cmp::Ordering::Greater });
    all.into_iter().next()
}

/// Whether an address opens in Chromium: the site's own `engine`, else the one for every site.
pub fn wants(every_site: &str, site: Option<&str>, url: &str) -> bool {
    if !url.starts_with("http://") && !url.starts_with("https://") {
        return false; // Valerie's own pages, files and extensions' pages need WebKit
    }
    match site.unwrap_or(every_site) {
        "chromium" if site.is_some() => true,
        "chromium" => {
            let host = crate::filters::host_of(url).to_ascii_lowercase();
            !PROTECTED.iter().any(|p| crate::filters::site_matches(p, &host))
        }
        _ => false,
    }
}

/// Downloads and installs it. `progress` hears how much has arrived, 0 to 100. Off the main thread.
pub fn install(release: &Release, progress: impl Fn(u64)) -> Result<()> {
    let apps = folder().join("app");
    let work = folder().join("incoming");
    let _ = std::fs::remove_dir_all(&work);
    std::fs::create_dir_all(&work)?;
    let result = (|| {
        let archive = work.join("chromium.tar.xz");
        let mut curl = crate::platform::command("curl").args(["-fsSL", "--retry", "2", "--connect-timeout", "30", "--proto", "=https,file", "-o"]).arg(&archive).arg(&release.url).spawn().context("couldn't start the download")?;
        let ended = loop {
            if let Some(status) = curl.try_wait()? {
                break status;
            }
            let have = std::fs::metadata(&archive).map_or(0, |m| m.len());
            progress((have * 100 / release.bytes.max(1)).min(99));
            std::thread::sleep(std::time::Duration::from_millis(300));
        };
        if !ended.success() {
            bail!("the download failed");
        }
        let sum = String::from_utf8(crate::platform::command("shasum").args(["-a", "256"]).arg(&archive).output()?.stdout)?;
        if !sum.split_whitespace().next().is_some_and(|s| s.eq_ignore_ascii_case(&release.sha256)) {
            bail!("the download was damaged (its checksum doesn't match)");
        }
        let unpacked = work.join("unpacked");
        std::fs::create_dir_all(&unpacked)?;
        if !crate::platform::command("tar").arg("-xf").arg(&archive).arg("-C").arg(&unpacked).status()?.success() {
            bail!("couldn't unpack the download");
        }
        let app = unpacked.join(APP);
        verify(&app)?;
        let to = apps.join(&release.version);
        std::fs::create_dir_all(&to)?;
        let _ = std::fs::remove_dir_all(to.join(APP));
        std::fs::rename(&app, to.join(APP)).context("couldn't put it in place")?;
        Ok(())
    })();
    let _ = std::fs::remove_dir_all(&work);
    look_again();
    result
}

fn verify(app: &Path) -> Result<()> {
    let ok = |args: &[&str]| crate::platform::command("codesign").arg("--verify").args(args).arg(app).status().is_ok_and(|s| s.success());
    if !ok(&["--deep", "--strict"]) {
        bail!("its signature is broken, so it wasn't installed");
    }
    // A test copy's own build isn't signed by us.
    let own = crate::update::is_test_instance() && std::env::var_os("VALERIE_CHROMIUM_RELEASE").is_some();
    if !own && !ok(&["--test-requirement", SIGNED_BY_US]) {
        bail!("it isn't signed by Valerie, so it wasn't installed");
    }
    Ok(())
}

/// Takes it off the disk, with everything its pages kept. While it's running it can still write some, which goes at the
/// next start.
pub fn remove() -> Result<()> {
    std::fs::remove_dir_all(folder().join("app"))?;
    let _ = std::fs::remove_dir_all(profiles());
    look_again();
    Ok(())
}

/// At launch, before any page: versions that a newer one replaced, and data that was asked to go while it ran.
pub fn tidy() {
    let apps = folder().join("app");
    if let Some((version, _)) = newest(&apps) {
        for old in std::fs::read_dir(&apps).into_iter().flatten().flatten().filter(|e| e.file_name().to_string_lossy() != version) {
            let _ = std::fs::remove_dir_all(old.path());
        }
    } else {
        let _ = std::fs::remove_dir_all(profiles());
    }
    for name in std::fs::read_to_string(folder().join(FORGET)).unwrap_or_default().lines().filter(|n| !n.is_empty() && n.chars().all(|c| c.is_ascii_hexdigit())) {
        let _ = std::fs::remove_dir_all(profiles().join(name));
    }
    let _ = std::fs::remove_file(folder().join(FORGET));
}

/// Profiles whose data goes at the next start, a folder name on each line.
const FORGET: &str = "forget";

/// Remembers to delete what a profile's pages kept: Chromium holds the files open while it runs.
pub fn forget_at_next_start(profile: &str) {
    use std::io::Write;
    let name = profile_folder(profile);
    if profiles().join(&name).exists() {
        let file = std::fs::OpenOptions::new().create(true).append(true).open(folder().join(FORGET));
        if let Err(e) = file.and_then(|mut f| writeln!(f, "{name}")) {
            crate::log::line("chromium", format!("couldn't note which data to delete: {e}"));
        }
    }
}

/// Whether Valerie already offered the download for a setting that needs it; true from then on.
pub fn offered_before() -> bool {
    let mark = folder().join("offered");
    let before = mark.exists();
    let _ = std::fs::create_dir_all(folder()).and_then(|_| std::fs::write(&mark, ""));
    before
}

/// A newer version than the one installed: security fixes, so it's fetched without asking.
pub fn update_waiting() -> Option<Release> {
    let (have, _) = installed()?;
    release().filter(|r| crate::update::newer(&r.version, &have))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_sites_engine_wins_over_the_one_for_every_site() {
        assert!(!wants("webkit", None, "https://a.com/"));
        assert!(wants("webkit", Some("chromium"), "https://a.com/"));
        assert!(wants("chromium", None, "https://a.com/"));
        assert!(!wants("chromium", Some("webkit"), "https://a.com/"));
    }

    #[test]
    fn valeries_own_pages_and_protected_video_stay_in_webkit() {
        for url in ["valerie://page/settings", "file:///a.html", "about:blank", "webkit-extension://x/", "https://www.netflix.com/watch/1"] {
            assert!(!wants("chromium", None, url), "{url}");
        }
        assert!(wants("webkit", Some("chromium"), "https://www.netflix.com/"));
        assert!(wants("chromium", None, "https://notnetflix.com/"));
    }

    #[test]
    fn a_site_told_its_chrome_hears_it_everywhere() {
        assert!(agent_of("156.0.35.1").contains(" Chrome/156.0.0.0 "));
        let names = chrome_names("156.0.35.1", "27.0.0");
        assert_eq!(names["brands"][0], serde_json::json!({ "brand": "Google Chrome", "version": "156" }));
        assert_eq!(names["fullVersionList"][1]["version"], "156.0.0.0");
    }

    #[test]
    fn the_newest_complete_version_is_used() {
        let dir = std::env::temp_dir().join(format!("valerie-chromium-test-{}", std::process::id()));
        for v in ["156.0.9", "156.0.35", "junk"] {
            let f = dir.join(v).join(APP).join("Contents/Frameworks");
            std::fs::create_dir_all(&f).unwrap();
            std::fs::write(f.join("libvalerie_chromium.dylib"), "").unwrap();
        }
        std::fs::create_dir_all(dir.join("157.0.1")).unwrap(); // half installed
        assert_eq!(newest(&dir).unwrap().0, "156.0.35");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// VALERIE_DATA_DIR=<empty folder> VALERIE_CHROMIUM_RELEASE=<json> cargo test -- --ignored a_package
    #[test]
    #[ignore = "needs a package from scripts/build-chromium.sh"]
    fn a_package_is_checked_installed_and_removed() {
        let real = release().expect("VALERIE_CHROMIUM_RELEASE names a release");
        assert!(folder().starts_with(std::env::var("VALERIE_DATA_DIR").unwrap()));
        let damaged = Release { sha256: "0".repeat(64), ..real.clone() };
        assert!(install(&damaged, |_| ()).unwrap_err().to_string().contains("damaged"));
        assert!(installed().is_none());
        install(&real, |percent| assert!(percent < 100)).unwrap();
        let (version, app) = installed().unwrap();
        assert_eq!(version, real.version);
        assert!(verify(&app).is_ok());
        // A file changed after signing is refused.
        std::fs::write(app.join("Contents/Resources/extra"), "x").unwrap();
        assert!(verify(&app).is_err());
        remove().unwrap();
        assert!(installed().is_none());
    }

    #[test]
    fn the_pinned_release_can_be_read() {
        let r: Release = serde_json::from_str(RELEASE).unwrap();
        assert!(r.url.is_empty() || (r.url.starts_with("https://") && r.sha256.len() == 64 && r.bytes > 0));
    }
}
