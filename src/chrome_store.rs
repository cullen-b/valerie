//! Adding an extension from the Chrome Web Store: download its package, unpack it into the extensions folder, and let
//! Valerie's usual "Load this extension?" question take it from there.
use anyhow::{bail, Context, Result};
use std::path::Path;

/// Marks a folder that came from the store, so adding the same extension again updates it and nothing else.
const MARKER: &str = ".chrome-web-store-id";
/// The extension's public key in base64, as a manifest's `key`: with it Chromium gives it the store's id.
const KEY: &str = ".chrome-web-store-key";
/// The Chrome version Valerie asks the store as, and that store extensions are told they run in.
const CHROME: &str = "142.0.7444.60";
/// Put first in a store extension's background and pages (`prepare`).
const SHIM: &str = include_str!("../ui/extension-shim.js");
const SHIM_FILE: &str = "valerie-shim.js";
/// Which shim a prepared folder carries, so it's only redone when the shim changes.
const STAMP: &str = ".valerie-shim";
const START: &str = "/* Valerie: Chrome behaviour WebKit lacks (ui/extension-shim.js) */";
const END: &str = "/* Valerie: end of shim */";
/// Mirrors `ext_more::SIGN_IN_PAGE` (that module is Mac-only).
const SIGN_IN_PAGE: &str = "valerie-sign-in.html";
/// Put first in the scripts that a store extension runs in pages. Until its background has started and opened
/// `storage.session` to them, WebKit has no such object there, and Vimium's scripts stop in the pages open at launch.
const PAGE_SHIM: &str = r#"(() => { for (const a of [globalThis.chrome, globalThis.browser]) { const s = a && a.storage; if (!s || s.session) continue;
  const none = (v) => (...x) => { const f = x.find((y) => typeof y === "function"); if (f) f(v); else return Promise.resolve(v); };
  try { Object.defineProperty(s, "session", { value: { get: none({}), set: none(), remove: none(), clear: none(), getBytesInUse: none(0), setAccessLevel: none(), onChanged: s.onChanged }, configurable: true, enumerable: true });
    (globalThis.__valerieKept = globalThis.__valerieKept || []).push(s); } catch (_) {} } })();"#;
const TAG: &str = "<script src=\"/valerie-shim.js\"></script>";

/// The extension's ID from a store link or a bare ID.
pub fn extension_id(link_or_id: &str) -> Option<String> {
    let s = link_or_id.trim().trim_end_matches('/');
    let s = s.split(['?', '#']).next().unwrap_or(s);
    let last = s.rsplit('/').next().unwrap_or(s).to_ascii_lowercase();
    (last.len() == 32 && last.bytes().all(|b| (b'a'..=b'p').contains(&b))).then_some(last)
}

/// The zip inside a store package (CRX2 or CRX3).
pub fn zip_of(crx: &[u8]) -> Result<&[u8]> {
    let u32_at = |i: usize| crx.get(i..i + 4).map(|b| u32::from_le_bytes([b[0], b[1], b[2], b[3]]) as usize);
    if crx.get(..4) != Some(b"Cr24") {
        bail!("the download isn't an extension package");
    }
    let start = match u32_at(4) {
        Some(3) => u32_at(8).map(|n| 12 + n),
        Some(2) => u32_at(8).zip(u32_at(12)).map(|(k, s)| 16 + k + s),
        _ => None,
    };
    let zip = start.and_then(|s| crx.get(s..)).context("the extension package is cut short")?;
    if zip.get(..2) != Some(b"PK") {
        bail!("the extension package has no files in it");
    }
    Ok(zip)
}

/// The public key in a store package's header that belongs to this id.
fn key_of(crx: &[u8], id: &str) -> Option<Vec<u8>> {
    let u32_at = |i: usize| crx.get(i..i + 4).map(|b| u32::from_le_bytes([b[0], b[1], b[2], b[3]]) as usize);
    let fits = |k: &[u8]| crate::chromium_extensions::id_of(k) == id;
    if crx.get(..4)? != b"Cr24" {
        return None;
    }
    if u32_at(4)? == 2 {
        return crx.get(16..16 + u32_at(8)?).filter(|k| fits(k)).map(<[u8]>::to_vec);
    }
    // CRX3: a protobuf message with proofs (fields 2 and 3), each with its key in field 1.
    fn fields(mut b: &[u8]) -> Vec<(u64, &[u8])> {
        fn number(b: &mut &[u8]) -> Option<u64> {
            let mut n = 0;
            for shift in (0..64).step_by(7) {
                let (first, rest) = b.split_first()?;
                *b = rest;
                n |= u64::from(first & 127) << shift;
                if first & 128 == 0 {
                    return Some(n);
                }
            }
            None
        }
        let mut out = Vec::new();
        while let Some(tag) = number(&mut b).filter(|t| t & 7 == 2) {
            let Some(value) = number(&mut b).and_then(|len| b.get(..len as usize)) else { break };
            out.push((tag >> 3, value));
            b = &b[value.len()..];
        }
        out
    }
    let header = crx.get(12..12 + u32_at(8)?)?;
    let proofs = fields(header).into_iter().filter(|(f, _)| *f == 2 || *f == 3);
    proofs.flat_map(|(_, p)| fields(p)).find(|(f, k)| *f == 1 && fits(k)).map(|(_, k)| k.to_vec())
}

fn download(id: &str, to: &Path, first_bytes: Option<u32>) -> Result<Vec<u8>> {
    let url = format!("https://clients2.google.com/service/update2/crx?response=redirect&prodversion={CHROME}&acceptformat=crx2,crx3&x=id%3D{id}%26uc");
    let mut c = crate::platform::command("curl");
    c.args(["-fsSL", "--max-time", "120", "--proto", "=https", "-o"]).arg(to);
    if let Some(n) = first_bytes {
        c.arg("-r").arg(format!("0-{}", n - 1));
    }
    let ok = c.arg(&url).status()?.success();
    let bytes = std::fs::read(to).unwrap_or_default();
    if !ok || bytes.is_empty() {
        bail!("the Chrome Web Store didn't send extension {id} (check the link, or it may not be available)");
    }
    Ok(bytes)
}

/// An extension added before Valerie kept keys gets its own from the store. Nothing to do for the others.
pub fn fetch_key(dir: &Path) -> Result<()> {
    let Ok(id) = std::fs::read_to_string(dir.join(MARKER)) else { return Ok(()) };
    if dir.join(KEY).is_file() {
        return Ok(());
    }
    let to = dir.join(".key-download");
    let got = download(id.trim(), &to, Some(65_536));
    let _ = std::fs::remove_file(&to);
    let key = key_of(&got?, id.trim()).context("its package has no key for its id")?;
    std::fs::write(dir.join(KEY), crate::mcp::base64(&key))?;
    Ok(())
}

/// A store extension for Chromium: a copy as the store sent it, without Valerie's shims for WebKit and with its key. It
/// always has the same place, because its files are Chromium's while it runs. Other folders load as they are.
pub fn chromium_copy(dir: &Path, into: &Path) -> Result<std::path::PathBuf> {
    let Ok(installed) = std::fs::metadata(dir.join(MARKER)).and_then(|m| m.modified()) else { return Ok(dir.to_path_buf()) };
    let key = std::fs::read_to_string(dir.join(KEY)).context("its key isn't here yet")?;
    let text = std::fs::read_to_string(dir.join("manifest.json"))?;
    let secs = installed.duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    let stamp = crate::blocking::hash(&format!("1{key}{text}{secs}"));
    let name = dir.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let target = into.join(&name);
    let stamp_file = into.join(format!("{name}.version"));
    if target.is_dir() && std::fs::read_to_string(&stamp_file).is_ok_and(|s| s == stamp) {
        return Ok(target);
    }
    std::fs::create_dir_all(into)?;
    let tmp = into.join(format!(".{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&tmp);
    if !crate::platform::command("cp").arg("-cR").arg(dir).arg(&tmp).status()?.success() {
        bail!("couldn't copy {} to {}", dir.display(), tmp.display());
    }
    // Chrome refuses a folder with the store's own `_metadata` in it.
    let _ = std::fs::remove_dir_all(tmp.join("_metadata"));
    for extra in [SHIM_FILE, STAMP, SIGN_IN_PAGE, MARKER, KEY] {
        let _ = std::fs::remove_file(tmp.join(extra));
    }
    clean(&tmp)?;
    let mut manifest: serde_json::Value = serde_json::from_str(text.trim_start_matches('\u{feff}'))?;
    if let Some(m) = manifest.as_object_mut() {
        m.insert("key".into(), key.trim().into());
        m.remove("update_url");
    }
    std::fs::write(tmp.join("manifest.json"), serde_json::to_string_pretty(&manifest)?)?;
    let _ = std::fs::remove_dir_all(&target);
    std::fs::rename(&tmp, &target).with_context(|| format!("couldn't move the copy into {}", target.display()))?;
    std::fs::write(stamp_file, stamp)?;
    Ok(target)
}

/// Takes Valerie's shims out of scripts and pages again.
fn clean(dir: &Path) -> Result<()> {
    for e in std::fs::read_dir(dir)?.flatten() {
        let (p, t) = (e.path(), e.file_type()?);
        let kind = p.extension().map(|x| x.to_ascii_lowercase()).unwrap_or_default();
        if t.is_dir() {
            clean(&p)?;
        } else if t.is_file() && (kind == "js" || kind == "mjs" || kind == "html" || kind == "htm") {
            let Ok(was) = std::fs::read_to_string(&p) else { continue };
            let now = if kind == "js" || kind == "mjs" { without_shim(&was).to_string() } else { was.replace(TAG, "") };
            if now != was {
                std::fs::write(&p, now)?;
            }
        }
    }
    Ok(())
}

/// A folder name from the manifest's name (looked up in its translations when it's a `__MSG_x__` key).
fn folder_name(dir: &Path, id: &str) -> String {
    let manifest = std::fs::read_to_string(dir.join("manifest.json")).ok().and_then(|t| serde_json::from_str(t.trim_start_matches('\u{feff}')).ok()).unwrap_or_default();
    let name = crate::extensions::manifest_text(&manifest, "name", dir);
    let slug = name.to_ascii_lowercase().split(|c: char| !c.is_ascii_alphanumeric()).filter(|w| !w.is_empty()).collect::<Vec<_>>().join("-");
    if slug.is_empty() { id.to_string() } else { slug.chars().take(40).collect::<String>().trim_end_matches('-').to_string() }
}

fn unzip(zip: &Path, to: &Path) -> Result<()> {
    let mut cmd = if cfg!(target_os = "macos") {
        let mut c = crate::platform::command("ditto");
        c.args(["-x", "-k"]).arg(zip).arg(to);
        c
    } else if cfg!(windows) {
        let mut c = crate::platform::command("tar");
        c.arg("-xf").arg(zip).arg("-C").arg(to);
        c
    } else {
        let mut c = crate::platform::command("unzip");
        c.args(["-q", "-o"]).arg(zip).arg("-d").arg(to);
        c
    };
    if !cmd.status().context("couldn't run the unzip tool")?.success() {
        bail!("couldn't unpack the extension");
    }
    Ok(())
}

/// Download the extension behind `link_or_id` into `dir/<name>`; returns the folder name.
pub fn add(link_or_id: &str, dir: &Path) -> Result<String> {
    let id = extension_id(link_or_id).context("that isn't a Chrome Web Store link or extension ID (32 letters a to p)")?;
    std::fs::create_dir_all(dir).with_context(|| format!("couldn't make {}", dir.display()))?;
    let work = dir.join(format!(".adding-{id}"));
    let _ = std::fs::remove_dir_all(&work);
    std::fs::create_dir_all(&work)?;
    let result = (|| -> Result<String> {
        let crx = work.join("package.crx");
        let bytes = download(&id, &crx, None)?;
        let zip = work.join("package.zip");
        std::fs::write(&zip, zip_of(&bytes)?)?;
        let files = work.join("files");
        std::fs::create_dir_all(&files)?;
        unzip(&zip, &files)?;
        if !files.join("manifest.json").is_file() {
            bail!("the extension has no manifest.json");
        }
        let name = folder_name(&files, &id);
        let dest = dir.join(&name);
        if dest.exists() {
            let theirs = std::fs::read_to_string(dest.join(MARKER)).unwrap_or_default();
            if theirs.trim() != id {
                bail!("there's already an extension folder called {name} that didn't come from this store page");
            }
            std::fs::remove_dir_all(&dest).with_context(|| format!("couldn't replace {}", dest.display()))?;
        }
        std::fs::write(files.join(MARKER), &id)?;
        if let Some(key) = key_of(&bytes, &id) {
            std::fs::write(files.join(KEY), crate::mcp::base64(&key))?;
        }
        prepare(&files, true)?;
        std::fs::rename(&files, &dest).with_context(|| format!("couldn't move it into {}", dest.display()))?;
        Ok(name)
    })();
    let _ = std::fs::remove_dir_all(&work);
    if let Err(e) = &result {
        crate::log::line("extensions", format!("adding {id} from the Chrome Web Store: {e:#}"));
    }
    result
}

/// A path from the manifest, if it's a plain file inside `dir` (not a link, not outside it).
fn inside(dir: &Path, rel: &str) -> Option<std::path::PathBuf> {
    let rel = rel.trim_start_matches('/');
    if rel.split(['/', '\\']).any(|p| p == "..") || Path::new(rel).is_absolute() {
        return None;
    }
    let p = dir.join(rel);
    std::fs::symlink_metadata(&p).ok().filter(|m| m.is_file()).map(|_| p)
}

/// The script without a shim this put in front of it before.
fn without_shim(source: &str) -> &str {
    let mut s = source;
    if s.starts_with(START) {
        if let Some(i) = s.find(END) {
            s = s[i + END.len()..].trim_start_matches('\n');
        }
    }
    let import = format!("import \"/{SHIM_FILE}\";\n");
    s.strip_prefix(import.as_str()).unwrap_or(s)
}

/// The page with the shim's script tag as the first thing in its head.
fn page_with_shim(html: &str) -> String {
    let html = html.replace(TAG, "");
    let lower = html.to_ascii_lowercase();
    let at = lower.find("<head").and_then(|h| lower[h..].find('>').map(|e| h + e + 1)).or_else(|| {
        lower.trim_start().starts_with("<!doctype").then(|| lower.find('>').map(|e| e + 1)).flatten()
    }).unwrap_or(0);
    format!("{}{TAG}{}", &html[..at], &html[at..])
}

fn html_files(dir: &Path, out: &mut Vec<std::path::PathBuf>) {
    for e in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let Ok(t) = e.file_type() else { continue };
        let p = e.path();
        if t.is_dir() {
            html_files(&p, out);
        } else if t.is_file() && p.extension().is_some_and(|x| x.eq_ignore_ascii_case("html") || x.eq_ignore_ascii_case("htm")) {
            out.push(p);
        }
    }
}

/// Put the shim first in a store extension's background and in every page it ships, so it runs before the extension's
/// own code. manifest.json is never changed (Valerie's "Load this extension?" answer is tied to it). Folders that didn't
/// come from the store, and ones already carrying this shim, are left alone. `log_pages`: extensions.log_page_problems.
pub fn prepare(dir: &Path, log_pages: bool) -> Result<()> {
    if !dir.join(MARKER).is_file() {
        return Ok(());
    }
    let script = SHIM.replace("__VALERIE_CHROME__", CHROME).replace("__VALERIE_LOG_PAGES__", if log_pages { "true" } else { "false" });
    let version = crate::blocking::hash(&format!("{script}{PAGE_SHIM}"));
    if std::fs::read_to_string(dir.join(STAMP)).ok().as_deref() == Some(version.as_str()) {
        return Ok(());
    }
    let manifest: serde_json::Value = serde_json::from_str(std::fs::read_to_string(dir.join("manifest.json"))?.trim_start_matches('\u{feff}'))?;
    std::fs::write(dir.join(SHIM_FILE), &script)?;
    let bg = &manifest["background"];
    let module = bg["type"].as_str() == Some("module");
    let first = bg["service_worker"].as_str().or_else(|| bg["scripts"].get(0).and_then(|v| v.as_str()));
    if let Some(path) = first.and_then(|f| inside(dir, f)) {
        let source = std::fs::read_to_string(&path)?;
        let rest = without_shim(&source);
        let out = if module && bg["service_worker"].is_string() { format!("import \"/{SHIM_FILE}\";\n{rest}") } else { format!("{START}\n{script}\n{END}\n{rest}") };
        std::fs::write(&path, out)?;
    }
    if manifest["permissions"].as_array().is_some_and(|a| a.iter().any(|p| p == "storage")) {
        let firsts: std::collections::BTreeSet<&str> = manifest["content_scripts"].as_array().into_iter().flatten()
            .filter(|c| c["world"].as_str() != Some("MAIN")).filter_map(|c| c["js"][0].as_str()).filter(|f| Some(*f) != first).collect();
        for path in firsts.into_iter().filter_map(|f| inside(dir, f)) {
            // Some are data that isn't UTF-8 text; those stay as they are.
            if let Ok(source) = std::fs::read_to_string(&path) {
                std::fs::write(&path, format!("{START}\n{PAGE_SHIM}\n{END}\n{}", without_shim(&source)))?;
            }
        }
    }
    // A page of its own for Valerie to reach the background through (src/ext_more.rs, `sign_in`).
    std::fs::write(dir.join(SIGN_IN_PAGE), "<!doctype html><html><head><meta charset=\"utf-8\"></head></html>\n")?;
    let mut pages = vec![];
    html_files(dir, &mut pages);
    for p in pages {
        if let Ok(html) = std::fs::read_to_string(&p) {
            std::fs::write(&p, page_with_shim(&html))?;
        }
    }
    std::fs::write(dir.join(STAMP), version)?;
    Ok(())
}

/// The folder to load a store extension from: a copy under `ready` with this build's shim, so a newer Valerie never
/// rewrites files an older one still running is loading (it opened a tab per shim request). Other folders load as they are.
pub fn ready_copy(dir: &Path, ready: &Path, log_pages: bool) -> Result<std::path::PathBuf> {
    let Ok(installed) = std::fs::metadata(dir.join(MARKER)).and_then(|m| m.modified()) else { return Ok(dir.to_path_buf()) };
    let manifest = std::fs::read_to_string(dir.join("manifest.json"))?;
    let secs = installed.duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    let key = crate::blocking::hash(&format!("{SHIM}{PAGE_SHIM}{log_pages}{manifest}{secs}"));
    let name = dir.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let target = ready.join(format!("{name}-{key}"));
    if !target.join(STAMP).is_file() {
        std::fs::create_dir_all(ready)?;
        let tmp = ready.join(format!(".{name}-{key}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&tmp);
        // -c: an APFS clone, so the copy takes no extra space.
        let clone = if cfg!(target_os = "macos") { "-cR" } else { "-R" };
        if !crate::platform::command("cp").arg(clone).arg(dir).arg(&tmp).status()?.success() {
            bail!("couldn't copy {} to {}", dir.display(), tmp.display());
        }
        prepare(&tmp, log_pages)?;
        if std::fs::rename(&tmp, &target).is_err() {
            let _ = std::fs::remove_dir_all(&tmp);
            if !target.join(STAMP).is_file() {
                bail!("couldn't move the copy into {}", target.display());
            }
        }
    }
    // Copies for other versions, unused for a week, are left over from earlier builds or installs.
    let week = std::time::Duration::from_secs(7 * 24 * 3600);
    for e in std::fs::read_dir(ready).into_iter().flatten().flatten() {
        let other = e.file_name().to_string_lossy().strip_prefix(&format!("{name}-")).is_some_and(|k| k.len() == 16) && e.path() != target;
        let old = e.metadata().and_then(|m| m.modified()).ok().and_then(|t| t.elapsed().ok()).is_some_and(|age| age > week);
        if other && old {
            let _ = std::fs::remove_dir_all(e.path());
        }
    }
    let half_day = std::time::Duration::from_secs(12 * 3600);
    if target.metadata().and_then(|m| m.modified()).ok().and_then(|t| t.elapsed().ok()).is_none_or(|age| age > half_day) {
        if let Ok(f) = std::fs::File::open(&target) {
            let _ = f.set_modified(std::time::SystemTime::now());
        }
    }
    Ok(target)
}

#[cfg(test)]
mod tests {
    use super::*;

    const ID: &str = "nngceckbapebfimnlniiiahkandclblb";

    #[test]
    fn ids_come_from_links_or_stand_alone() {
        assert_eq!(extension_id(&format!("https://chromewebstore.google.com/detail/bitwarden-password-manager/{ID}")).as_deref(), Some(ID));
        assert_eq!(extension_id(&format!("https://chrome.google.com/webstore/detail/bitwarden/{ID}?hl=en")).as_deref(), Some(ID));
        assert_eq!(extension_id(&format!("  {}/ ", ID.to_uppercase())).as_deref(), Some(ID));
        assert_eq!(extension_id("nngceckbapebfimnlniiiahkandclblz"), None);
        assert_eq!(extension_id("nngceckbapebfimnlniiiahkandclbl"), None);
        assert_eq!(extension_id("../../etc/passwd"), None);
    }

    #[test]
    fn package_headers_are_stripped() {
        let mut v3 = b"Cr24".to_vec();
        v3.extend(3u32.to_le_bytes());
        v3.extend(2u32.to_le_bytes());
        v3.extend(b"xxPK\x03\x04");
        assert_eq!(zip_of(&v3).unwrap(), b"PK\x03\x04");
        let mut v2 = b"Cr24".to_vec();
        v2.extend(2u32.to_le_bytes());
        v2.extend(1u32.to_le_bytes());
        v2.extend(2u32.to_le_bytes());
        v2.extend(b"kssPK");
        assert_eq!(zip_of(&v2).unwrap(), b"PK");
        assert!(zip_of(b"PK\x03\x04").is_err());
        let mut short = b"Cr24".to_vec();
        short.extend(3u32.to_le_bytes());
        short.extend(99u32.to_le_bytes());
        assert!(zip_of(&short).is_err());
    }

    #[test]
    fn folder_names_come_from_the_manifest_or_its_translations() {
        let dir = std::env::temp_dir().join(format!("valerie-cws-name-{}", std::process::id()));
        std::fs::create_dir_all(dir.join("_locales/en")).unwrap();
        std::fs::write(dir.join("manifest.json"), r#"{"name":"__MSG_extName__","default_locale":"en"}"#).unwrap();
        std::fs::write(dir.join("_locales/en/messages.json"), r#"{"extName":{"message":"Bitwarden Password Manager"}}"#).unwrap();
        assert_eq!(folder_name(&dir, ID), "bitwarden-password-manager");
        std::fs::write(dir.join("manifest.json"), r#"{"name":"uBlock Origin"}"#).unwrap();
        assert_eq!(folder_name(&dir, ID), "ublock-origin");
        std::fs::write(dir.join("manifest.json"), r#"{"name":"…"}"#).unwrap();
        assert_eq!(folder_name(&dir, ID), ID);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn extensions_load_from_a_copy_and_the_folder_stays_as_installed() {
        let base = std::env::temp_dir().join(format!("valerie-cws-ready-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        let (dir, ready) = (base.join("exts/bitwarden"), base.join("ready"));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("manifest.json"), r#"{"manifest_version":3,"background":{"service_worker":"bg.js"}}"#).unwrap();
        std::fs::write(dir.join("bg.js"), "start();\n").unwrap();
        assert_eq!(ready_copy(&dir, &ready, true).unwrap(), dir, "not from the store: loads as it is");
        std::fs::write(dir.join(MARKER), ID).unwrap();
        let copy = ready_copy(&dir, &ready, true).unwrap();
        assert!(copy.starts_with(&ready) && copy.file_name().unwrap().to_string_lossy().starts_with("bitwarden-"));
        assert!(std::fs::read_to_string(copy.join("bg.js")).unwrap().starts_with(START));
        assert_eq!(std::fs::read_to_string(dir.join("bg.js")).unwrap(), "start();\n", "the installed folder is never changed");
        assert!(!dir.join(SHIM_FILE).exists());
        assert_eq!(ready_copy(&dir, &ready, true).unwrap(), copy, "made once");
        let other = ready_copy(&dir, &ready, false).unwrap();
        assert_ne!(other, copy, "a different shim gets its own copy, so the first one's user keeps theirs");
        assert!(copy.join(STAMP).is_file() && other.join(STAMP).is_file());
        std::fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn the_key_that_belongs_to_the_id_is_found_in_a_package() {
        let (ours, stores) = (b"the extension's own key".as_slice(), b"the store's key".as_slice());
        let id = crate::chromium_extensions::id_of(ours);
        assert!(id.len() == 32 && extension_id(&id).as_deref() == Some(&id));
        let field = |tag: u8, v: &[u8]| [&[tag, v.len() as u8], v].concat();
        let proof = |key: &[u8]| field(0x12, &[field(0x0a, key), field(0x12, b"signature")].concat());
        let header = [proof(stores), proof(ours)].concat();
        let v3 = [b"Cr24".as_slice(), &3u32.to_le_bytes(), &(header.len() as u32).to_le_bytes(), &header, b"PK"].concat();
        assert_eq!(key_of(&v3, &id).as_deref(), Some(ours));
        assert_eq!(key_of(&v3, ID), None, "nobody else's key");
        assert_eq!(key_of(&v3[..20], &id), None);
        let v2 = [b"Cr24".as_slice(), &2u32.to_le_bytes(), &(ours.len() as u32).to_le_bytes(), &1u32.to_le_bytes(), ours, b"sPK"].concat();
        assert_eq!(key_of(&v2, &id).as_deref(), Some(ours));
        assert_eq!(key_of(b"PK", &id), None);
    }

    #[test]
    fn chromium_gets_the_extension_as_the_store_sent_it() {
        let base = std::env::temp_dir().join(format!("valerie-cws-chromium-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        let (dir, into) = (base.join("exts/tester"), base.join("chromium"));
        std::fs::create_dir_all(dir.join("_metadata")).unwrap();
        std::fs::write(dir.join("manifest.json"), r#"{"manifest_version":3,"update_url":"https://x","background":{"service_worker":"bg.js"},"action":{"default_popup":"p.html"}}"#).unwrap();
        std::fs::write(dir.join("bg.js"), "start();\n").unwrap();
        std::fs::write(dir.join("p.html"), "<html><head></head><body>hi</body></html>").unwrap();
        assert_eq!(chromium_copy(&dir, &into).unwrap(), dir, "not from the store: loads as it is");
        std::fs::write(dir.join(MARKER), ID).unwrap();
        assert!(chromium_copy(&dir, &into).is_err(), "without its key it would get another id");
        std::fs::write(dir.join(KEY), "a2V5").unwrap();
        prepare(&dir, true).unwrap();
        let copy = chromium_copy(&dir, &into).unwrap();
        assert_eq!(copy, into.join("tester"));
        assert_eq!(std::fs::read_to_string(copy.join("bg.js")).unwrap(), "start();\n");
        assert_eq!(std::fs::read_to_string(copy.join("p.html")).unwrap(), "<html><head></head><body>hi</body></html>");
        let m: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(copy.join("manifest.json")).unwrap()).unwrap();
        assert!(m["key"] == "a2V5" && m["update_url"].is_null() && m["background"]["service_worker"] == "bg.js");
        for gone in ["_metadata", MARKER, KEY, SHIM_FILE, STAMP] {
            assert!(!copy.join(gone).exists(), "{gone}");
        }
        std::fs::write(copy.join("mine"), "").unwrap();
        assert!(chromium_copy(&dir, &into).unwrap().join("mine").exists(), "made once");
        std::fs::write(dir.join("manifest.json"), r#"{"manifest_version":3,"version":"2"}"#).unwrap();
        assert!(!chromium_copy(&dir, &into).unwrap().join("mine").exists(), "a new version makes a new one");
        std::fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn scripts_for_pages_get_their_own_small_shim() {
        let dir = std::env::temp_dir().join(format!("valerie-cws-pages-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("manifest.json"), r#"{"manifest_version":3,"permissions":["storage"],"background":{"service_worker":"bg.js"},
            "content_scripts":[{"js":["a.js","b.js"]},{"js":["bg.js"]},{"js":["main.js"],"world":"MAIN"}]}"#).unwrap();
        for f in ["a.js", "b.js", "bg.js", "main.js"] {
            std::fs::write(dir.join(f), "start();\n").unwrap();
        }
        std::fs::write(dir.join(MARKER), ID).unwrap();
        prepare(&dir, true).unwrap();
        std::fs::remove_file(dir.join(STAMP)).unwrap();
        prepare(&dir, true).unwrap();
        let read = |f: &str| std::fs::read_to_string(dir.join(f)).unwrap();
        assert_eq!(read("a.js"), format!("{START}\n{PAGE_SHIM}\n{END}\nstart();\n"), "once, however often it's prepared");
        assert_eq!(read("b.js"), "start();\n", "the first script of a group is enough");
        assert!(!read("bg.js").contains(PAGE_SHIM), "the background's shim is the bigger one");
        assert_eq!(read("main.js"), "start();\n", "the page's own world has no extension features");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn the_shim_goes_first_once() {
        let dir = std::env::temp_dir().join(format!("valerie-cws-shim-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("popup")).unwrap();
        let manifest = r#"{"manifest_version":3,"background":{"service_worker":"bg.js"}}"#;
        std::fs::write(dir.join("manifest.json"), manifest).unwrap();
        std::fs::write(dir.join("bg.js"), "start();\n").unwrap();
        std::fs::write(dir.join("popup/index.html"), "<!doctype html><html><HEAD><title>x</title></head></html>").unwrap();
        prepare(&dir, true).unwrap();
        assert_eq!(std::fs::read_to_string(dir.join("bg.js")).unwrap(), "start();\n", "not from the store: untouched");
        std::fs::write(dir.join(MARKER), ID).unwrap();
        prepare(&dir, true).unwrap();
        std::fs::remove_file(dir.join(STAMP)).unwrap();
        prepare(&dir, true).unwrap();
        let bg = std::fs::read_to_string(dir.join("bg.js")).unwrap();
        assert!(bg.starts_with(START) && bg.ends_with(&format!("{END}\nstart();\n")) && bg.matches(START).count() == 1, "{bg}");
        assert!(bg.contains(CHROME) && !bg.contains("__VALERIE_"));
        let page = std::fs::read_to_string(dir.join("popup/index.html")).unwrap();
        assert_eq!(page, format!("<!doctype html><html><HEAD>{TAG}<title>x</title></head></html>"));
        assert_eq!(std::fs::read_to_string(dir.join("manifest.json")).unwrap(), manifest);
        std::fs::write(dir.join("manifest.json"), r#"{"background":{"service_worker":"bg.js","type":"module"}}"#).unwrap();
        std::fs::remove_file(dir.join(STAMP)).unwrap();
        prepare(&dir, true).unwrap();
        assert_eq!(std::fs::read_to_string(dir.join("bg.js")).unwrap(), format!("import \"/{SHIM_FILE}\";\nstart();\n"));
        std::fs::write(dir.join("manifest.json"), r#"{"background":{"service_worker":"../outside.js"}}"#).unwrap();
        std::fs::remove_file(dir.join(STAMP)).unwrap();
        prepare(&dir, true).unwrap();
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
