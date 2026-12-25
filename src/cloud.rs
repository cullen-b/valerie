//! Sync through a cloud that keeps plain files (iCloud, Google Drive) instead of a Git repo.
//! The design: docs/superpowers/specs/2026-12-24-icloud-and-google-sync-design.md
//!
//! `run` is the counterpart of `sync::run`. It works between three things: this folder, the cloud, and the **base**: the files
//! as the cloud last had them when this device looked, kept in the data folder. What differs from the base on one side changed there.
//! Each round takes the cloud's changes in first, saves the base, and then sends what's still different here.
//!
//! What must never happen is that files go away because a cloud is empty, new, another person's or out of reach. So a deletion
//! is only believed when the base is of the very same place, and the base is forgotten as soon as anything about that is in doubt.
use crate::config::SyncConfig;
use crate::crypt::KEY_FILE;
use crate::sync::{DeviceTabs, Options, Outcome, State};
use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{Duration, Instant};

/// Every file in the cloud by its path, with a version that changes whenever its bytes do.
pub type Listing = BTreeMap<String, String>;
/// What a put changes: new bytes, or `None` to delete.
pub type Changes = BTreeMap<String, Option<Vec<u8>>>;

/// What a put did. `Moved`: another device changed something first and nothing was written, so look and merge again.
#[derive(Debug, PartialEq)]
pub enum Put {
    /// What `list` gave last, with this put on top.
    Done(Listing),
    Moved,
}

/// One cloud. Paths and bytes are those of the GitHub repo; calls block, so they run on sync's own thread. Errors are whole
/// sentences for people.
pub trait Store {
    /// Names the account and the place in it; another answer than last time means starting over, not deletions. Asked before each
    /// `list`. A cloud that was wiped and filled again by another device has to have another name, so an ID made with the first
    /// file belongs in it.
    fn place(&self) -> Result<String>;
    /// An empty listing is a cloud that nothing was saved to yet (or that was wiped).
    fn list(&self) -> Result<Listing>;
    /// Each file with the version that its bytes belong to. A file that is gone is left out; any other trouble is an error.
    fn get(&self, paths: &[String]) -> Result<BTreeMap<String, (String, Vec<u8>)>>;
    /// Writes and deletes all or nothing, and only if nothing in the cloud changed since the last `list`.
    fn put(&self, changes: &Changes, message: &str) -> Result<Put>;
    /// How long a file that's listed and never there may still turn up, before this device sends its own copy.
    fn patience(&self) -> Duration {
        Duration::ZERO
    }
}

/// The ways to sync besides GitHub that this computer can offer, by their name in `sync.through`.
pub fn offered(c: &SyncConfig) -> Vec<&'static str> {
    let mut out = Vec::new();
    if c.offer_icloud && crate::cloud_icloud::possible() {
        out.push("icloud");
    }
    if crate::google::offered(c) {
        out.push("google");
    }
    out
}

/// The cloud that `sync.through` names.
pub fn open(c: &SyncConfig) -> Result<Box<dyn Store>> {
    match c.through.as_str() {
        "icloud" => Ok(Box::new(crate::cloud_icloud::ICloud::open()?)),
        "google" => Ok(Box::new(crate::cloud_google::GoogleStore::open(c)?)),
        other => bail!("sync.through is {other:?}; use github, icloud or google"),
    }
}

/// A file as both sides last had it.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct Kept {
    version: String,
    digest: String,
}

/// What the cloud had at the last look. Its texts are beside it (`text_path`), for merging line by line.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
struct Base {
    place: String,
    /// The same random word is in the settings folder: another folder, or an emptied one, isn't what this describes.
    mark: String,
    files: BTreeMap<String, Kept>,
    untold: Untold,
    /// In the cloud, and not here because this disk takes the name for another file's ("Foo.css" beside "foo.css").
    blocked: BTreeSet<String>,
    /// The GitHub repo's `.git` was moved out of the folder, so one that's there now is from an older Valerie.
    git_moved: bool,
    /// The digests from before starting over. The cloud's old copy of a file mustn't win over a newer one here.
    #[serde(skip)]
    was: BTreeMap<String, String>,
    /// The cloud's config.yaml as this sync found it, before this device's changes went on top.
    #[serde(skip)]
    settings: Option<String>,
}

/// What a sync took in and then couldn't tell, because it failed after that.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
struct Untold {
    joined: bool,
    plugins: Vec<String>,
    programs: Vec<String>,
    chats: bool,
}

/// Files larger than this stay on this device.
const LARGEST: u64 = 25 << 20;
/// Valerie's own folder in the settings folder: the base's mark, and files on their way in.
const OWN: &str = ".sync";
const ROUNDS: usize = 6;

fn home() -> PathBuf {
    crate::config::data_dir().join("sync-cloud")
}

fn text_path(digest: &str) -> PathBuf {
    home().join("texts").join(digest)
}

fn mark_path(dir: &Path) -> PathBuf {
    dir.join(OWN).join("mark")
}

fn random_word() -> String {
    crate::crypt::hex(&crate::crypt::random::<8>())
}

/// Through a file beside it, so that nobody ever sees half of it.
fn write_whole(path: &Path, bytes: &[u8]) -> Result<()> {
    std::fs::create_dir_all(path.parent().context("no folder")?)?;
    let tmp = path.with_extension(format!("tmp-{}", random_word()));
    std::fs::write(&tmp, bytes).and_then(|()| std::fs::rename(&tmp, path)).inspect_err(|_| _ = std::fs::remove_file(&tmp)).with_context(|| format!("couldn't write {}", path.display()))
}

impl Base {
    /// The base of this folder, if there is one.
    fn load(dir: &Path) -> Base {
        let b: Base = std::fs::read(home().join("base.json")).ok().and_then(|s| serde_json::from_slice(&s).ok()).unwrap_or_default();
        let mark = std::fs::read_to_string(mark_path(dir)).unwrap_or_default();
        if b.mark.is_empty() || mark != b.mark {
            return Base::default();
        }
        b
    }

    fn save(&mut self, dir: &Path) -> Result<()> {
        if self.mark.is_empty() {
            self.mark = random_word();
        }
        write_whole(&home().join("base.json"), &serde_json::to_vec(self)?)?;
        if std::fs::read_to_string(mark_path(dir)).ok().as_ref() != Some(&self.mark) {
            write_whole(&mark_path(dir), self.mark.as_bytes())?;
        }
        let used: BTreeSet<&str> = self.files.values().map(|k| k.digest.as_str()).collect();
        for e in std::fs::read_dir(home().join("texts")).into_iter().flatten().flatten() {
            if !used.contains(&*e.file_name().to_string_lossy()) {
                let _ = std::fs::remove_file(e.path());
            }
        }
        Ok(())
    }

    /// Remember a text for the next merge.
    fn keep_text(digest: &str, bytes: &[u8]) -> Result<()> {
        let to = text_path(digest);
        if text(bytes).is_none() || to.exists() {
            return Ok(());
        }
        write_whole(&to, bytes)
    }
}

fn text(b: &[u8]) -> Option<&str> {
    std::str::from_utf8(b).ok().filter(|t| !t.contains('\0'))
}

/// `*` and `?` in one part of a path, as in .gitignore. Capitals don't matter, because they don't on most disks.
fn fits(pattern: &[char], name: &[char]) -> bool {
    match pattern.split_first() {
        None => name.is_empty(),
        Some(('*', rest)) => (0..=name.len()).any(|i| fits(rest, &name[i..])),
        Some(('?', rest)) => !name.is_empty() && fits(rest, &name[1..]),
        Some((c, rest)) => name.first() == Some(c) && fits(rest, &name[1..]),
    }
}

/// What doesn't sync: the same list as for GitHub, and the simple lines of the person's own .gitignore. Such a file is left
/// alone on both sides, so a line added later neither sends nor deletes anything.
struct Ignored(Vec<Vec<Vec<char>>>);

impl Ignored {
    fn new(own: &str) -> Ignored {
        let line = |l: &str| {
            let mut l = l.trim().to_lowercase();
            // "[ab]" counts as any letter: ignoring too much is safer than sending too much.
            while let Some((a, z)) = l.find('[').and_then(|a| Some((a, a + l[a..].find(']')?))) {
                l.replace_range(a..=z, "?");
            }
            // "!keep this" takes a file out of the list again: leaving it ignored is the safe way to not know that.
            if l.is_empty() || l.starts_with(['#', '!']) {
                return None;
            }
            let anywhere = !l.trim_end_matches('/').contains('/');
            let mut parts: Vec<Vec<char>> = l.split('/').filter(|p| !p.is_empty()).map(|p| p.chars().collect()).collect();
            if anywhere {
                parts.insert(0, vec!['*', '*']);
            }
            Some(parts)
        };
        Ignored(crate::sync::GITIGNORE.iter().copied().chain([".git", OWN]).chain(own.lines()).filter_map(line).collect())
    }

    fn has(&self, path: &str) -> bool {
        fn along(pattern: &[Vec<char>], path: &[Vec<char>]) -> bool {
            match pattern.split_first() {
                // A folder in the list takes everything below it along.
                None => true,
                Some((p, rest)) if p.iter().collect::<String>() == "**" => if rest.is_empty() { !path.is_empty() } else { (0..path.len()).any(|i| along(rest, &path[i..])) },
                Some((p, rest)) => path.split_first().is_some_and(|(n, more)| fits(p, n) && along(rest, more)),
            }
        }
        let parts: Vec<Vec<char>> = path.to_lowercase().split('/').map(|p| p.chars().collect()).collect();
        self.0.iter().any(|p| along(p, &parts))
    }
}

/// Names at the top that mean something to Valerie. Most disks take "Plugins" or "pluginſ" for the same folder, and then what
/// arrives in it would get past everything that looks for "plugins/".
const KNOWN: [&str; 12] = ["plugins", "config.yaml", KEY_FILE, "devices", "chats", "boosts", "layouts", "strings", "reference", "tasks", "extensions", ".gitignore"];

/// A path that stays inside the folder, whoever wrote it, and that says what it is.
fn safe(path: &str) -> bool {
    let top = path.split('/').next().unwrap_or_default();
    !path.is_empty()
        && !path.contains(['\\', ':', '\0'])
        && path.split('/').all(|p| !p.is_empty() && p != "." && p != "..")
        && top.is_ascii()
        && KNOWN.iter().all(|k| top == *k || !top.eq_ignore_ascii_case(k))
}

/// Whether what's on the disk at this path, if anything, has exactly this name.
fn spelled_so(dir: &Path, path: &str) -> bool {
    let mut at = dir.to_path_buf();
    for part in path.split('/') {
        if std::fs::symlink_metadata(at.join(part)).is_err() {
            return true;
        }
        if !std::fs::read_dir(&at).into_iter().flatten().flatten().any(|e| e.file_name() == part) {
            return false;
        }
        at.push(part);
    }
    true
}

/// The digest of a file, read again only when its size or time changed: a sync looks every minute.
fn digest_of(path: &Path, about: &std::fs::Metadata) -> std::io::Result<String> {
    type Stamp = (u64, std::time::SystemTime, (i64, i64));
    static SEEN: std::sync::Mutex<BTreeMap<PathBuf, (Stamp, String)>> = std::sync::Mutex::new(BTreeMap::new());
    #[cfg(unix)]
    let touched = (std::os::unix::fs::MetadataExt::ctime(about), std::os::unix::fs::MetadataExt::ctime_nsec(about));
    #[cfg(not(unix))]
    let touched = (0, 0);
    let time = about.modified()?;
    // A copy can bring an old time along, but not the moment at which it was made.
    let stamp = (about.len(), time, touched);
    let mut seen = SEEN.lock().unwrap_or_else(|e| e.into_inner());
    if let Some((_, d)) = seen.get(path).filter(|(s, _)| *s == stamp) {
        return Ok(d.clone());
    }
    let d = crate::sync::digest(&std::fs::read(path)?);
    // One changed this very moment may change again within the clock's step.
    if time.elapsed().is_ok_and(|e| e.as_secs() >= 2) {
        seen.insert(path.to_path_buf(), (stamp, d.clone()));
    }
    Ok(d)
}

/// This folder's files by path, with a digest of each, and what's left alone here (links, large files) besides `Ignored`.
struct Mine {
    files: BTreeMap<String, String>,
    alone: Vec<String>,
    ignored: Ignored,
}

impl Mine {
    /// Anything that can't be read is an error: it would look deleted.
    fn look(dir: &Path) -> Result<Mine> {
        let own = match std::fs::read(dir.join(".gitignore")) {
            Ok(b) => String::from_utf8_lossy(&b).into_owned(),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => String::new(),
            Err(e) => return Err(e).context("couldn't read .gitignore"),
        };
        let mut out = Mine { files: BTreeMap::new(), alone: Vec::new(), ignored: Ignored::new(&own) };
        out.walk(dir, "")?;
        Ok(out)
    }

    fn walk(&mut self, dir: &Path, under: &str) -> Result<()> {
        let folder = dir.join(under);
        for e in std::fs::read_dir(&folder).with_context(|| format!("couldn't read {}", folder.display()))? {
            let e = e?;
            let Some(name) = e.file_name().to_str().map(str::to_string) else { continue };
            let path = if under.is_empty() { name } else { format!("{under}/{name}") };
            if self.ignored.has(&path) {
                continue;
            }
            let kind = e.file_type()?;
            if kind.is_dir() {
                self.walk(dir, &path)?;
                continue;
            }
            let about = e.metadata()?;
            if !kind.is_file() || !safe(&path) || about.len() > LARGEST {
                self.alone.push(path);
            } else {
                match digest_of(&e.path(), &about) {
                    Ok(d) => _ = self.files.insert(path, d),
                    Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
                    Err(e) => return Err(e).with_context(|| format!("couldn't read {path}")),
                }
            }
        }
        Ok(())
    }

    /// Whether this path syncs from and to this device.
    fn syncs(&self, path: &str) -> bool {
        safe(path) && !self.ignored.has(path) && !self.alone.iter().any(|a| path.strip_prefix(a.as_str()).is_some_and(|r| r.is_empty() || r.starts_with('/')))
    }
}

/// Both sides' changes to a text, line by line. Where both changed the same lines, `mine` stays, and the second answer says that
/// lines of `theirs` were left out. None: too much changed to compare.
fn merge_lines(base: &str, mine: &str, theirs: &str) -> Option<(String, bool)> {
    fn lines(t: &str) -> Vec<&str> {
        t.split('\n').collect()
    }
    let (b, m, t) = (lines(base), lines(mine), lines(theirs));
    let (in_mine, in_theirs) = (same_lines(&b, &m)?, same_lines(&b, &t)?);
    let mut out: Vec<&str> = Vec::new();
    let (mut ib, mut im, mut it, mut clash) = (0, 0, 0, false);
    loop {
        // The next line that all three have.
        let next = (ib..b.len()).find_map(|i| Some((i, in_mine[i]?, in_theirs[i]?)));
        let (eb, em, et) = next.unwrap_or((b.len(), m.len(), t.len()));
        let (was, ours, others) = (&b[ib..eb], &m[im..em], &t[it..et]);
        clash |= ours != was && others != was && ours != others;
        out.extend(if ours == was { others } else { ours });
        if next.is_none() {
            return Some((out.join("\n"), clash));
        }
        out.push(b[eb]);
        (ib, im, it) = (eb + 1, em + 1, et + 1);
    }
}

/// For each line of `a`, where it is in `b` (the longest common subsequence).
fn same_lines(a: &[&str], b: &[&str]) -> Option<Vec<Option<usize>>> {
    let start = a.iter().zip(b).take_while(|(x, y)| x == y).count();
    let end = a[start..].iter().rev().zip(b[start..].iter().rev()).take_while(|(x, y)| x == y).count();
    let (ma, mb) = (&a[start..a.len() - end], &b[start..b.len() - end]);
    if ma.len().checked_mul(mb.len())? > 16_000_000 {
        return None;
    }
    let w = mb.len() + 1;
    let mut best = vec![0u32; (ma.len() + 1) * w];
    for i in (0..ma.len()).rev() {
        for j in (0..mb.len()).rev() {
            best[i * w + j] = if ma[i] == mb[j] { best[(i + 1) * w + j + 1] + 1 } else { best[(i + 1) * w + j].max(best[i * w + j + 1]) };
        }
    }
    let mut out: Vec<Option<usize>> = (0..start).map(Some).collect();
    let (mut i, mut j) = (0, 0);
    while i < ma.len() {
        if j < mb.len() && ma[i] == mb[j] {
            out.push(Some(start + j));
            (i, j) = (i + 1, j + 1);
        } else if j < mb.len() && best[i * w + j + 1] > best[(i + 1) * w + j] {
            j += 1;
        } else {
            out.push(None);
            i += 1;
        }
    }
    out.extend((0..end).map(|k| Some(b.len() - end + k)));
    Some(out)
}

/// Sealed with the sync passphrase.
fn sealed(path: &str) -> bool {
    path.ends_with(".enc") && (path.starts_with("devices/") || path.starts_with("chats/"))
}

/// The settings and the key's file come back when they're missing on one side: nobody deletes those on purpose.
fn always_there(path: &str) -> bool {
    path == "config.yaml" || path == KEY_FILE
}

/// Where files go that a sync takes away here, a folder for each time: those of the last 30 days, and the last ten in any case.
fn set_aside(dir: &Path, aside: &Path, path: &str) -> Result<()> {
    let to = aside.join(path);
    std::fs::create_dir_all(to.parent().context("no folder")?)?;
    std::fs::copy(dir.join(path), &to).with_context(|| format!("couldn't set {path} aside"))?;
    Ok(())
}

fn aside_folder() -> PathBuf {
    let all = crate::config::data_dir().join("before-sync");
    // Only what this function named: somebody may keep other things there.
    let made = |name: &str| name.split_once('-').filter(|(_, w)| w.len() == 16 && w.bytes().all(|c| c.is_ascii_hexdigit())).and_then(|(t, _)| t.parse::<u64>().ok());
    let mut old: Vec<(u64, PathBuf)> = std::fs::read_dir(&all).into_iter().flatten().flatten().filter_map(|e| Some((made(e.file_name().to_str()?)?, e.path()))).collect();
    old.sort();
    let recent = crate::state::now().saturating_sub(30 * 86_400);
    for (_, p) in old.iter().rev().skip(9).filter(|(t, _)| *t < recent) {
        let _ = std::fs::remove_dir_all(p);
    }
    all.join(format!("{}-{}", crate::state::now(), random_word()))
}

/// Before GitHub is used again in a folder that synced through a cloud since: its checkout is out of date, and files that
/// came from the cloud would look like this device's changes to the repo. Joining again lets the repo's files win.
pub fn leave(dir: &Path) -> Result<()> {
    if !mark_path(dir).exists() {
        return Ok(());
    }
    if dir.join(".git").exists() {
        move_git(dir).or_else(|_| std::fs::remove_dir_all(dir.join(".git")))?;
    }
    std::fs::remove_dir_all(dir.join(OWN))?;
    Ok(())
}

fn move_git(dir: &Path) -> std::io::Result<()> {
    let to = aside_folder();
    std::fs::create_dir_all(&to)?;
    std::fs::rename(dir.join(".git"), to.join("git"))
}

/// Whether the folder is a checkout of the sync repo, and not of some repo that the person made there.
fn is_checkout(dir: &Path, repo: &str) -> bool {
    let config = std::fs::read_to_string(dir.join(".git/config")).unwrap_or_default();
    let ssh = crate::github::ssh_url(repo);
    !repo.is_empty() && config.lines().filter_map(|l| l.trim().strip_prefix("url = ")).any(|u| u == repo || Some(u) == ssh.as_deref())
}

/// Copies of these files, before a checkout of the repo writes over them. Where the repo has a file and there's a folder here,
/// or the other way round, all of it is copied.
pub fn set_all_aside<'a>(dir: &Path, paths: impl Iterator<Item = &'a str>) -> Result<()> {
    fn whole(dir: &Path, to: &Path, path: &str) -> Result<()> {
        if dir.join(path).is_file() {
            return set_aside(dir, to, path);
        }
        for e in std::fs::read_dir(dir.join(path)).into_iter().flatten().flatten() {
            whole(dir, to, &format!("{path}/{}", e.file_name().to_string_lossy()))?;
        }
        Ok(())
    }
    let to = aside_folder();
    for path in paths {
        let file = path.match_indices('/').map(|(i, _)| &path[..i]).find(|p| dir.join(p).is_file());
        whole(dir, &to, file.unwrap_or(path))?;
    }
    Ok(())
}

/// Sealed files here that another passphrase than this one's (`key_file`) sealed: nobody there could read them.
pub fn set_sealed_aside(dir: &Path, key_file: &[u8]) -> Result<()> {
    match std::fs::read(dir.join(KEY_FILE)) {
        Ok(mine) if mine != key_file => {}
        _ => return Ok(()),
    }
    let to = aside_folder();
    for sub in ["devices", "chats"] {
        for e in std::fs::read_dir(dir.join(sub)).into_iter().flatten().flatten() {
            let path = format!("{sub}/{}", e.file_name().to_string_lossy());
            if sealed(&path) {
                set_aside(dir, &to, &path)?;
                std::fs::remove_file(e.path())?;
            }
        }
    }
    Ok(())
}

/// What a look at the cloud changes here.
#[derive(Default)]
struct Plan {
    /// New bytes, or None to delete.
    here: Changes,
    /// The cloud has another passphrase than this folder.
    rekeyed: bool,
    /// The cloud's settings take the place of this device's.
    joined: bool,
    /// Nothing is known of what both sides had before, so the cloud's files win.
    first: bool,
    /// The other device's side of a clash that this device won: nobody else may have it any more.
    lost: BTreeMap<String, Vec<u8>>,
    base: BTreeMap<String, Kept>,
}

/// When a sealed chat was last added to.
fn chat_time(key: Option<&crate::crypt::Key>, bytes: &[u8]) -> Option<u64> {
    let v: serde_json::Value = serde_json::from_slice(&crate::crypt::open(key?, bytes).ok()?).ok()?;
    v["chat"]["updated"].as_u64()
}

/// The merge itself, without touching anything. `got` has the bytes of every file whose version isn't the base's.
fn plan(dir: &Path, me: &str, key: Option<&crate::crypt::Key>, base: &Base, mine: &Mine, listing: &Listing, got: &BTreeMap<String, Vec<u8>>) -> Result<Plan> {
    let first = base.files.is_empty();
    let mut p = Plan { rekeyed: got.get(KEY_FILE).is_some_and(|k| mine.files.get(KEY_FILE).is_some_and(|m| *m != crate::sync::digest(k))), first, ..Default::default() };
    let own = |path: &str| path.starts_with(&format!("devices/{me}."));
    let paths: BTreeSet<&String> = mine.files.keys().chain(base.files.keys()).chain(listing.keys()).filter(|x| mine.syncs(x)).collect();
    for path in paths {
        let (m, b, version) = (mine.files.get(path), base.files.get(path), listing.get(path));
        let changed_here = m != b.map(|b| &b.digest);
        let Some(version) = version else {
            // Not in the cloud. What's new here goes there; what was in both was deleted there.
            let gone = m.is_some() && if p.rekeyed && sealed(path) { true } else { b.is_some() && !changed_here && !always_there(path) && !own(path) };
            if gone {
                p.here.insert(path.clone(), None);
            }
            continue;
        };
        let Some(theirs) = got.get(path) else {
            p.base.insert(path.clone(), b.context("a file of the cloud is missing")?.clone());
            continue;
        };
        let digest = crate::sync::digest(theirs);
        p.base.insert(path.clone(), Kept { version: version.clone(), digest: digest.clone() });
        if m == Some(&digest) {
            continue;
        }
        let takes = m.is_none() || (first && base.was.get(path) != Some(&digest)) || path == KEY_FILE || (p.rekeyed && sealed(path)) || (!changed_here && !own(path));
        if takes {
            p.joined |= first && path == "config.yaml" && m.is_some();
            p.here.insert(path.clone(), Some(theirs.clone()));
        } else if !own(path) {
            // Changed on both sides: by line where there's a common text, and this device's file otherwise.
            let ours = std::fs::read(dir.join(path)).with_context(|| format!("couldn't read {path}"))?;
            // A chat that grew on two devices: the newer one counts, as when chats are read.
            if path.starts_with("chats/") && sealed(path) && chat_time(key, theirs) > chat_time(key, &ours) {
                p.here.insert(path.clone(), Some(theirs.clone()));
                p.lost.insert(path.clone(), ours);
                continue;
            }
            let before = b.and_then(|b| std::fs::read(text_path(&b.digest)).ok());
            let merged = before.as_deref().and_then(text).zip(text(&ours)).zip(text(theirs)).and_then(|((b, m), t)| merge_lines(b, m, t));
            let parses = |t: &str| serde_yaml::from_str::<serde_yaml::Value>(t).is_ok();
            // Two good files can make one that YAML doesn't take (the same section twice).
            let merged = merged.filter(|(t, _)| path != "config.yaml" || parses(t) || !text(&ours).is_some_and(parses));
            if merged.as_ref().is_none_or(|(_, clash)| *clash) {
                p.lost.insert(path.clone(), theirs.clone());
            }
            if let Some((t, _)) = merged.filter(|(t, _)| t.as_bytes() != ours) {
                p.here.insert(path.clone(), Some(t.into_bytes()));
            }
        }
    }
    Ok(p)
}

/// Hold plugins and agents' programs that `here` brings, as they'll be on disk.
fn hold(dir: &Path, mine: &Mine, here: &Changes, untold: &mut Untold) {
    let plugin = |p: &str| p.strip_prefix("plugins/").and_then(|r| r.split_once('/')).map(|(n, f)| (n.to_string(), f.to_string()));
    let names: BTreeSet<String> = here.keys().filter_map(|p| plugin(p)).map(|(n, _)| n).collect();
    let mut plugins = Vec::new();
    for name in names {
        let mut files: BTreeMap<String, Vec<u8>> = mine.files.keys().filter_map(|p| Some((plugin(p).filter(|(n, _)| *n == name)?.1, std::fs::read(dir.join(p)).ok()?))).collect();
        for (p, bytes) in here {
            if let Some((_, f)) = plugin(p).filter(|(n, _)| *n == name) {
                match bytes {
                    Some(b) => _ = files.insert(f, b.clone()),
                    None => _ = files.remove(&f),
                }
            }
        }
        plugins.push((name, files.into_iter().collect()));
    }
    let programs = match here.get("config.yaml") {
        Some(Some(new)) => {
            let before = std::fs::read(dir.join("config.yaml")).map(|t| crate::sync::agent_commands(&t)).unwrap_or_default();
            crate::sync::agent_commands(new).into_iter().filter(|c| !before.contains(c)).collect()
        }
        _ => Vec::new(),
    };
    let (a, b) = crate::trust::hold_arrivals(&plugins, &programs);
    untold.plugins.extend(a);
    untold.programs.extend(b);
}

/// Put the plan's files in place. Everything is on disk before the first file changes. False: somebody edited one of these
/// files meanwhile, and nothing was changed. `blocked` gets the paths whose name is taken here in another spelling.
fn apply(dir: &Path, mine: &Mine, plan: &Plan, blocked: &mut BTreeSet<String>) -> Result<bool> {
    let aside = aside_folder();
    for (path, bytes) in &plan.lost {
        write_whole(&aside.join(path), bytes)?;
    }
    if plan.here.is_empty() {
        return Ok(true);
    }
    let staged = dir.join(OWN).join(format!("in-{}", random_word()));
    std::fs::create_dir_all(&staged)?;
    let done = place(dir, mine, plan, &staged, &aside, blocked);
    let _ = std::fs::remove_dir_all(&staged);
    done
}

fn place(dir: &Path, mine: &Mine, plan: &Plan, staged: &Path, aside: &Path, blocked: &mut BTreeSet<String>) -> Result<bool> {
    for (i, bytes) in plan.here.values().enumerate() {
        if let Some(b) = bytes {
            std::fs::write(staged.join(i.to_string()), b).context("couldn't save what came from your other devices")?;
        }
    }
    for path in plan.here.keys() {
        let now = std::fs::read(dir.join(path)).ok().filter(|_| mine.files.contains_key(path) || spelled_so(dir, path)).map(|b| crate::sync::digest(&b));
        if now.as_ref() != mine.files.get(path) {
            return Ok(false);
        }
    }
    for path in plan.here.keys().filter(|p| mine.files.contains_key(*p)) {
        if plan.joined && path == "config.yaml" {
            std::fs::copy(dir.join(path), dir.join("config.before-sync.yaml"))?;
        }
        // What a merge writes has this device's lines in it already, so only what goes away is kept.
        if plan.first || plan.rekeyed || plan.here[path].is_none() {
            set_aside(dir, aside, path)?;
        }
    }
    for path in plan.here.iter().filter(|(_, b)| b.is_none()).map(|(p, _)| p) {
        let file = dir.join(path);
        std::fs::remove_file(&file).with_context(|| format!("couldn't delete {path}"))?;
        // An empty plugin folder would still count as a plugin.
        let mut up = file.parent();
        while let Some(d) = up.filter(|d| *d != dir && std::fs::remove_dir(d).is_ok()) {
            up = d.parent();
        }
    }
    for (i, (path, bytes)) in plan.here.iter().enumerate() {
        let Some(bytes) = bytes else { continue };
        let (from, to) = (staged.join(i.to_string()), dir.join(path));
        if !spelled_so(dir, path) {
            crate::log::line("sync", format!("{path} stays in the cloud: this disk takes it for a file or folder whose name has other capitals"));
            blocked.insert(path.clone());
            continue;
        }
        // One device made a folder where another has a file. What's here stays, and the other goes from the cloud with this sync.
        if to.is_dir() || to.ancestors().skip(1).take_while(|a| *a != dir).any(|a| a.is_file()) {
            crate::log::line("sync", format!("{path} can't be here: a file and a folder have the same name"));
            write_whole(&aside.join(path), bytes)?;
            continue;
        }
        std::fs::create_dir_all(to.parent().context("no folder")?).with_context(|| format!("couldn't make the folder of {path}"))?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            // Clouds don't keep whether a file can run, so a script says it itself.
            let mode = std::fs::metadata(&to).ok().map(|m| m.permissions().mode()).or(bytes.starts_with(b"#!").then_some(0o755));
            if let Some(mode) = mode {
                std::fs::set_permissions(&from, std::fs::Permissions::from_mode(mode))?;
            }
        }
        std::fs::rename(&from, &to).with_context(|| format!("couldn't write {path}"))?;
    }
    Ok(true)
}

/// Sync the config folder with a cloud: take in the other devices' changes (this one wins a clash on the same line), write this
/// device's files, send what's new, then read what the others wrote.
pub fn run(dir: &Path, me: &DeviceTabs, opt: &Options, store: &dyn Store) -> Result<Outcome> {
    std::fs::create_dir_all(dir)?;
    let mut opt = opt.clone();
    let mut st = State::load();
    let mut base = Base::load(dir);
    if base.git_moved && is_checkout(dir, &opt.remote) {
        crate::log::line("sync", "an older Valerie synced this folder with GitHub meanwhile: joining the cloud again");
        base = Base { untold: std::mem::take(&mut base.untold), ..Default::default() };
    }
    let mut changed = Vec::new();
    let done = rounds(dir, me, &mut opt, store, &mut st, &mut base, &mut changed);
    if done.is_err() {
        st.save();
        return done.map(|()| Outcome::default());
    }
    // An older Valerie doesn't know clouds, and would send what came from here to the repo.
    let mut moved = false;
    if is_checkout(dir, &opt.remote) {
        match move_git(dir) {
            Ok(()) => (moved, base.git_moved) = (true, true),
            Err(e) => crate::log::line("sync", format!("couldn't move the GitHub repo's .git away: {e}")),
        }
    }
    let untold = std::mem::take(&mut base.untold);
    if untold.chats {
        st.chats_read.clear();
    }
    let mut out = Outcome::default();
    (out.joined, out.held_plugins, out.held_programs) = (untold.joined, untold.plugins.clone(), untold.programs.clone());
    out.settings_before = base.settings.as_deref().and_then(crate::space_edits::spaces_in);
    crate::sync::finish(dir, me, &opt, &mut st, Some(&changed), &mut out);
    if moved || untold != Untold::default() {
        base.save(dir)?;
    }
    Ok(out)
}

/// What this device wrote last, forgotten. `joining`: it's new here, and hasn't read the others' files yet. That field of `State`
/// is only `sync`'s, so it goes by its name here.
fn start_over(joining: bool) -> State {
    serde_json::from_value(serde_json::json!({ "joining": joining })).unwrap_or_default()
}

fn is_joining(st: &State) -> bool {
    serde_json::to_value(st).is_ok_and(|v| v["joining"] == true)
}

/// Files that the cloud names and doesn't have, by place, path and version, since when.
static MISSING: Mutex<BTreeMap<[String; 3], Instant>> = Mutex::new(BTreeMap::new());

/// Whether the settings folder is still the one that the base describes, and wasn't emptied.
fn still_there(dir: &Path, base: &Base) -> bool {
    let marked = base.mark.is_empty() || std::fs::read_to_string(mark_path(dir)).is_ok_and(|m| m == base.mark);
    marked && (!base.files.contains_key("config.yaml") || dir.join("config.yaml").exists())
}

fn rounds(dir: &Path, me: &DeviceTabs, opt: &mut Options, store: &dyn Store, st: &mut State, base: &mut Base, changed: &mut Vec<String>) -> Result<()> {
    let mut missing = Listing::new();
    for _ in 0..ROUNDS {
        let place = store.place()?;
        let mut listing = store.list()?;
        // Another account, a new cloud, or one that was emptied: what's missing there wasn't deleted by anybody. The same when the
        // settings are gone here: then somebody emptied this folder, and that's no reason to empty the cloud and every other device.
        let emptied = !still_there(dir, base);
        if place != base.place || listing.is_empty() || emptied {
            if !base.files.is_empty() {
                crate::log::line("sync", if emptied { "the settings are gone here: starting over with the cloud's files" } else { "the cloud isn't the one from last time (or it was emptied): starting over with this device's files" });
            }
            let was = if emptied && dir.join("config.yaml").exists() {
                // These settings are fresh ones, and no newer than the cloud's.
                BTreeMap::new()
            } else if base.files.is_empty() {
                std::mem::take(&mut base.was)
            } else {
                base.files.iter().map(|(p, k)| (p.clone(), k.digest.clone())).collect()
            };
            *st = start_over(!listing.is_empty() && (place != base.place || is_joining(st)));
            // Before the base says that this device was here.
            st.save();
            *base = Base { place: place.clone(), untold: std::mem::take(&mut base.untold), git_moved: base.git_moved, was, ..Default::default() };
        }
        let was_empty = listing.is_empty();
        // Named by the cloud twice and never there: what this device has goes up again.
        let lost = std::mem::take(&mut missing);
        for p in lost.iter().filter(|(p, v)| listing.get(*p) == Some(*v)).map(|(p, _)| p.clone()).collect::<Vec<_>>() {
            let since = *MISSING.lock().unwrap_or_else(|e| e.into_inner()).entry([place.clone(), p.clone(), lost[&p].clone()]).or_insert_with(Instant::now);
            if since.elapsed() < store.patience() {
                crate::log::line("sync", format!("the cloud names {p} and doesn't have it (yet)"));
                bail!("one of your files hasn't arrived in the cloud yet. Valerie looks again later");
            }
            crate::log::line("sync", format!("the cloud lost {p}"));
            listing.remove(&p);
            base.files.remove(&p);
            missing.insert(p.clone(), lost[&p].clone());
        }
        let mine = Mine::look(dir)?;
        listing.retain(|p, _| mine.syncs(p));
        let before = base.clone();
        let want: Vec<String> = listing
            .iter()
            .filter(|(p, v)| base.files.get(*p).is_none_or(|b| b.version != **v) || (!mine.files.contains_key(*p) && (always_there(p) || base.blocked.contains(*p) && spelled_so(dir, p))))
            .map(|(p, _)| p.clone())
            .collect();
        let got = if want.is_empty() { BTreeMap::new() } else { store.get(&want)? };
        let gone: Vec<&String> = want.iter().filter(|p| got.get(*p).is_none_or(|(v, _)| *v != listing[*p])).collect();
        if !gone.is_empty() {
            missing.extend(gone.into_iter().map(|p| (p.clone(), listing[p].clone())));
            continue;
        }
        MISSING.lock().unwrap_or_else(|e| e.into_inner()).retain(|[at, p, _], _| *at != place || !got.contains_key(p));
        let got: BTreeMap<String, Vec<u8>> = got.into_iter().map(|(p, (_, b))| (p, b)).collect();
        let plan = plan(dir, &me.id, opt.key.as_ref(), base, &mine, &listing, &got)?;
        if opt.hold {
            hold(dir, &mine, &plan.here, &mut base.untold);
        }
        let mut blocked: BTreeSet<String> = base.blocked.iter().filter(|p| listing.contains_key(*p) && !got.contains_key(*p) && !mine.files.contains_key(*p)).cloned().collect();
        if !apply(dir, &mine, &plan, &mut blocked)? {
            continue;
        }
        // Emptied since the round began: saving the base would mark the folder as complete.
        if !still_there(dir, &before) {
            continue;
        }
        base.blocked = blocked;
        if plan.rekeyed {
            *st = start_over(is_joining(st));
        }
        for b in got.iter().filter(|(p, _)| !sealed(p)).map(|(_, b)| b) {
            Base::keep_text(&crate::sync::digest(b), b)?;
        }
        base.untold.joined |= plan.joined;
        base.untold.chats |= got.keys().any(|p| p.starts_with("chats/"));
        base.files = plan.base;
        if *base != before || base.mark.is_empty() {
            base.save(dir)?;
        }
        base.settings = base.files.get("config.yaml").and_then(|k| std::fs::read_to_string(text_path(&k.digest)).ok());
        changed.extend(want);

        // The key may have come just now, and iCloud Keychain may have what opens it.
        let key_file = crate::crypt::read_key_file(dir);
        opt.key = key_file.as_ref().and_then(|kf| opt.key.filter(|k| crate::crypt::fits(kf, k)).or_else(|| crate::crypt::stored_key(kf)));
        crate::sync::write_mine(dir, me, opt, st)?;

        let mine = Mine::look(dir)?;
        let mut send = Changes::new();
        // `write_mine` leaves the tabs out until the others' files are read here. A file from the last place mustn't go instead.
        let waits = is_joining(st) && (opt.encrypt || key_file.is_none());
        for (path, digest) in &mine.files {
            if base.files.get(path).is_some_and(|b| b.digest == *digest) {
                continue;
            }
            if waits && path.starts_with(&format!("devices/{}.json", me.id)) {
                continue;
            }
            // Another device's readable tabs, from a repo that isn't encrypted, don't go where everything else is sealed.
            if key_file.is_some() && path.starts_with("devices/") && path.ends_with(".json") && !path.starts_with(&format!("devices/{}.", me.id)) {
                continue;
            }
            send.insert(path.clone(), Some(std::fs::read(dir.join(path)).with_context(|| format!("couldn't read {path}"))?));
        }
        send.extend(base.files.keys().filter(|p| !mine.files.contains_key(*p) && mine.syncs(p) && !always_there(p) && !base.blocked.contains(*p)).map(|p| (p.clone(), None)));
        // The same again: what's missing now wasn't deleted by anybody.
        if !still_there(dir, base) {
            continue;
        }
        if send.is_empty() {
            return Ok(());
        }
        let Put::Done(now) = store.put(&send, &format!("Sync from {}", me.device))? else { continue };
        for (path, bytes) in &send {
            match bytes {
                Some(b) => {
                    let digest = crate::sync::digest(b);
                    if !sealed(path) {
                        Base::keep_text(&digest, b)?;
                    }
                    let version = now.get(path).context("the cloud didn't keep a file")?.clone();
                    base.files.insert(path.clone(), Kept { version, digest });
                }
                None => _ = base.files.remove(path),
            }
        }
        let after = store.place()?;
        if after != place && !was_empty {
            bail!("the cloud changed while Valerie was syncing. It tries again soon");
        }
        base.place = after;
        return base.save(dir);
    }
    bail!("your other devices were syncing at the same moment. Valerie tries again soon")
}

#[cfg(test)]
#[path = "cloud_tests.rs"]
mod tests;
