//! Sync through Google Drive: the `Store` of `src/cloud.rs` on Valerie's hidden folder there (`src/google.rs`).
//!
//! THE LAYOUT, which the phone shares (`GoogleSync.swift`; both sides' tests read `ios/fixtures/google-index.json`).
//! Drive has names that needn't be unique and no "write only if nobody else has" for a file that exists. What it does have:
//! IDs given out ahead of time, and a create that is refused (409) when the ID was used before. So nothing is ever
//! changed in place:
//!  - Each synced file is a Drive file called `file` that is never written again. New bytes are a new Drive file.
//!  - An index says which files there are now: path → Drive ID and SHA-256. It also names the ID of the index after it
//!    (`next`), so indexes form a chain, and the newest is the one whose `next` doesn't exist yet. Two devices that write
//!    at once both try to create that one ID, and the second is refused: it looks again and merges.
//!  - Writing the index is the one step that counts. A crash before it leaves files that nobody refers to, and nothing else.
//!  - An index is called `index-<seq, 8 digits>-<ID of the chain's first index>`, so that listing finds the newest.
//!  - The first index has no agreed ID. When two devices begin at once there are two chains: the longer one counts, and of
//!    equally long ones the one whose first ID is smaller. `place` names the chain, so a device whose chain lost starts over
//!    with the other one's files and sends its own again, and deletes nothing.
//!  - `old` lists what an index replaced, and when by Google's clock. It's deleted a day later: no list is that far
//!    behind, and no put takes longer than `LONGEST_PUT`. Once a week a computer sweeps up what a crash left.
//!  - An uploaded file is deleted at once only when its index was never sent, or when another device's index is in its
//!    place. While the answer is unknown it stays: that index may be there, and then it names the file.
//! Paths, sizes and times are readable to Google, as are the files that aren't sealed (settings and plugins).
use crate::cloud::{Changes, Listing, Put, Store};
use crate::google::{Drive, Problem};
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use std::cell::RefCell;
use std::collections::{BTreeMap, HashSet};
use std::sync::Mutex;
use std::time::{Duration, Instant, SystemTime};

const VERSION: u32 = 1;
const DAY: u64 = 86_400;
const WEEK: u64 = 7 * DAY;
const LONGEST_PUT: Duration = Duration::from_secs(15 * 60);
/// Uploads and downloads that run side by side.
const AT_ONCE: usize = 6;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct File {
    id: String,
    sha256: String,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct Index {
    /// The version of this layout.
    valerie: u32,
    seq: u64,
    first: String,
    next: String,
    /// Random, so that a writer who got no answer can tell its own index from another device's.
    by: String,
    files: BTreeMap<String, File>,
    /// Drive files that aren't needed any more, each with the time it was replaced.
    old: Vec<(String, u64)>,
    /// When a computer last looked for files that nobody refers to.
    swept: u64,
}

impl Index {
    fn listing(&self) -> Listing {
        self.files.iter().map(|(p, f)| (p.clone(), f.sha256.clone())).collect()
    }
}

/// The newest index and its ID. None: nothing was saved there yet, or it was wiped.
type Head = Option<(String, Index)>;

/// The newest index that each sign-in saw since Valerie started. An index never changes, so it needn't be fetched again, and
/// a list that doesn't show it yet can't hide it.
static LAST: Mutex<BTreeMap<String, (String, Index)>> = Mutex::new(BTreeMap::new());

/// Signs in on Google's page and keeps that only when the folder in this Google Drive answers. Blocks meanwhile.
pub fn set_up(config: &crate::config::SyncConfig) -> Result<()> {
    let client = crate::google::client(config).ok_or_else(|| anyhow::anyhow!("sync through Google Drive needs a Google client ID (sync.google_client_id)"))?;
    let site = crate::google::Site::default();
    let signed_in = crate::google::sign_in(&site, &client, &crate::google::open_page, Duration::from_secs(600))?;
    GoogleStore::new(Drive::new(site, client, &signed_in, Duration::from_secs(1))?).place()?;
    crate::google::store(&signed_in)
}

/// Files that the newest index names and Google doesn't have, since when. A file that was just uploaded may need a moment, and
/// whoever took it for lost would send an older copy up, so it only counts as lost after `LOST_AFTER`.
static MISSING: Mutex<BTreeMap<String, Instant>> = Mutex::new(BTreeMap::new());
const LOST_AFTER: Duration = Duration::from_secs(15 * 60);

fn missing_for(id: &str) -> Duration {
    MISSING.lock().unwrap_or_else(|e| e.into_inner()).entry(id.into()).or_insert_with(Instant::now).elapsed()
}

fn is_lost(id: &str) -> bool {
    MISSING.lock().unwrap_or_else(|e| e.into_inner()).get(id).is_some_and(|since| since.elapsed() >= LOST_AFTER)
}

pub struct GoogleStore {
    drive: Drive,
    /// What `list` last answered with, and when it was looked up.
    seen: RefCell<Option<(Head, Instant)>>,
    /// The ID that the first index gets, while there's none.
    first: RefCell<Option<String>>,
}

fn sha256(b: &[u8]) -> String {
    crate::crypt::hex(&<sha2::Sha256 as sha2::Digest>::digest(b))
}

fn name_of(seq: u64, first: &str) -> String {
    format!("index-{seq:08}-{first}")
}

/// "index-00000012-abc" → (12, "abc").
fn parse_name(name: &str) -> Option<(u64, &str)> {
    let (seq, first) = name.strip_prefix("index-")?.split_once('-')?;
    Some((seq.parse().ok()?, first)).filter(|_| !first.is_empty())
}

/// The order in which indexes count: the longest chain first, then the smaller first ID.
fn best_first(files: Vec<(String, String, u64)>) -> Vec<(u64, String, String)> {
    let mut all: Vec<(u64, String, String)> = files.iter().filter_map(|(id, name, _)| parse_name(name).map(|(s, f)| (s, f.to_string(), id.clone()))).collect();
    all.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
    all
}

/// Runs `job` for each item, a few at a time, and stops at the first error.
fn side_by_side<T: Sync, R: Send>(items: &[T], job: impl Fn(&T) -> Result<R> + Sync) -> Result<Vec<R>> {
    let mut out = Vec::with_capacity(items.len());
    for part in items.chunks(AT_ONCE) {
        let done: Vec<Result<R>> = std::thread::scope(|s| {
            let all: Vec<_> = part.iter().map(|i| s.spawn(|| job(i))).collect();
            all.into_iter().map(|h| h.join().unwrap_or_else(|_| Err(anyhow::anyhow!("a call to Google Drive stopped")))).collect()
        });
        for r in done {
            out.push(r?);
        }
    }
    Ok(out)
}

impl GoogleStore {
    pub fn new(drive: Drive) -> Self {
        GoogleStore { drive, seen: RefCell::new(None), first: RefCell::new(None) }
    }

    pub fn open(config: &crate::config::SyncConfig) -> Result<Self> {
        Ok(Self::new(Drive::open(config)?))
    }

    fn last(&self) -> Head {
        LAST.lock().unwrap_or_else(|e| e.into_inner()).get(&self.drive.key()).cloned()
    }

    fn remember(&self, id: &str, index: &Index) {
        LAST.lock().unwrap_or_else(|e| e.into_inner()).insert(self.drive.key(), (id.into(), index.clone()));
    }

    fn index(&self, id: &str) -> Result<Option<Index>> {
        if let Some((_, i)) = self.last().filter(|(k, _)| k == id) {
            return Ok(Some(i));
        }
        let Some(bytes) = self.drive.read(id)? else { return Ok(None) };
        // The version first: a later layout may not fit the rest.
        let v: serde_json::Value = serde_json::from_slice(&bytes).unwrap_or_default();
        if v["valerie"].as_u64().is_some_and(|n| n > u64::from(VERSION)) {
            bail!(Problem::Other("A newer Valerie wrote what's in Google Drive. Update Valerie here to go on syncing".into()));
        }
        match serde_json::from_value::<Index>(v) {
            Ok(i) => Ok(Some(i)),
            // Never the same as an empty cloud.
            Err(e) => {
                crate::log::line("sync", format!("an index in Google Drive can't be read: {e}"));
                bail!(Problem::Other("The list of synced files in Google Drive can't be read. Nothing here was changed".into()))
            }
        }
    }

    /// Looks up the newest index. The list may lag behind, so the chain is followed from there.
    fn head(&self) -> Result<Head> {
        let mut listed = self.drive.list("index-")?;
        if let Some((id, i)) = self.last().filter(|(id, _)| !listed.iter().any(|l| l.0 == *id)) {
            if self.drive.exists(&id)? {
                listed.push((id, name_of(i.seq, &i.first), 0));
            }
        }
        let all = best_first(listed);
        if all.is_empty() {
            return Ok(None);
        }
        for (_, _, id) in &all {
            let Some(mut index) = self.index(id)? else { continue };
            let mut id = id.clone();
            while let Some(after) = self.index(&index.next)? {
                id = std::mem::replace(&mut index, after).next;
            }
            self.remember(&id, &index);
            return Ok(Some((id, index)));
        }
        bail!(Problem::Other("Google Drive's files changed while Valerie looked. It tries again later".into()))
    }

    fn look(&self) -> Result<Head> {
        let head = self.head()?;
        *self.seen.borrow_mut() = Some((head.clone(), Instant::now()));
        Ok(head)
    }

    /// What was looked up a moment ago, else a new look.
    fn recent(&self) -> Result<Head> {
        if let Some((h, _)) = self.seen.borrow().as_ref().filter(|(_, at)| at.elapsed() < Duration::from_secs(5)) {
            return Ok(h.clone());
        }
        self.look()
    }

    fn moved(&self) -> Result<Put> {
        *self.seen.borrow_mut() = None;
        Ok(Put::Moved)
    }

    /// A put that failed cleans up as well, or a full Google Drive would never get its space back.
    fn after_failure(&self, head: &Head, googles: u64, e: &anyhow::Error) {
        let Some((id, index)) = head else { return };
        if googles > 0 && (index.swept + WEEK < googles || e.downcast_ref::<Problem>() == Some(&Problem::Full)) {
            self.sweep(id, index, googles);
        }
    }

    /// What was replaced over a day ago, and what a crash or a lost race left behind: older than a week and named by nobody.
    /// Best effort.
    fn sweep(&self, id: &str, index: &Index, now: u64) {
        let Ok(all) = self.drive.list("") else { return };
        // Only from the chain that counts: to a chain that lost, everybody else's files look unneeded.
        if best_first(all.clone()).first().is_none_or(|b| b.2 != id) {
            return;
        }
        let (expired, old): (Vec<_>, Vec<_>) = index.old.iter().partition(|(_, at)| at + DAY < now);
        let expired: HashSet<&str> = expired.iter().map(|o| o.0.as_str()).collect();
        let keep: HashSet<&str> = index.files.values().map(|f| f.id.as_str()).chain(old.iter().map(|o| o.0.as_str())).chain([id]).collect();
        let unused = |i: &str, made: u64| !keep.contains(i) && (expired.contains(i) || made > 0 && made + WEEK < now);
        let gone: Vec<&String> = all.iter().filter(|(i, _, made)| unused(i, *made)).map(|(i, ..)| i).take(500).collect();
        if !gone.is_empty() {
            crate::log::line("sync", format!("deleting {} files in Google Drive that nothing uses", gone.len()));
        }
        let drive = &self.drive;
        let _ = side_by_side(&gone, |i| drive.delete(i));
    }
}

impl Store for GoogleStore {
    fn place(&self) -> Result<String> {
        let head = self.recent()?;
        // The `list` that follows has to answer from this same look, or a place could go with another place's files.
        *self.seen.borrow_mut() = Some((head.clone(), Instant::now()));
        let first = match head {
            Some((_, i)) => i.first,
            None => {
                let mut kept = self.first.borrow_mut();
                if kept.is_none() {
                    *kept = Some(self.drive.ids(1)?.0.remove(0));
                }
                kept.clone().unwrap_or_default()
            }
        };
        Ok(format!("google/{first}"))
    }

    fn list(&self) -> Result<Listing> {
        Ok(self.recent()?.map(|(_, i)| i.listing()).unwrap_or_default())
    }

    fn get(&self, paths: &[String]) -> Result<BTreeMap<String, (String, Vec<u8>)>> {
        let seen = self.seen.borrow().as_ref().map(|(h, _)| h.clone());
        let Some((_, index)) = seen.map_or_else(|| self.look(), Ok)? else { return Ok(BTreeMap::new()) };
        let wanted: Vec<(&String, &File)> = paths.iter().filter_map(|p| index.files.get_key_value(p)).collect();
        let drive = &self.drive;
        let got = side_by_side(&wanted, |(p, f)| match drive.read(&f.id)? {
            Some(b) if sha256(&b) == f.sha256 => {
                MISSING.lock().unwrap_or_else(|e| e.into_inner()).remove(&f.id);
                Ok(Some(((*p).clone(), (f.sha256.clone(), b))))
            }
            found => {
                crate::log::line("sync", format!("{p} in Google Drive {}", if found.is_some() { "isn't what its index says" } else { "is gone" }));
                if missing_for(&f.id) >= LOST_AFTER {
                    return Ok(None);
                }
                bail!(Problem::Other("Google Drive's files changed while Valerie read them. It tries again later".into()))
            }
        });
        if got.is_err() {
            *self.seen.borrow_mut() = None;
        }
        Ok(got?.into_iter().flatten().collect())
    }

    fn put(&self, changes: &Changes, _message: &str) -> Result<Put> {
        let started = SystemTime::now();
        let listed = self.seen.borrow().as_ref().map(|(h, _)| h.as_ref().map(|(id, _)| id.clone()));
        let head = self.look()?;
        // Whatever moved since the last list: what this put answers with must hold nothing that wasn't fetched here.
        if listed.is_some_and(|l| l != head.as_ref().map(|(id, _)| id.clone())) {
            return self.moved();
        }
        // Known again only once this is through.
        *self.seen.borrow_mut() = None;
        let mut base = head.as_ref().map(|(_, i)| i.listing()).unwrap_or_default();
        // The same bytes go up again when Google lost them.
        base.retain(|p, _| !changes.get(p).is_some_and(Option::is_some) || !head.as_ref().is_some_and(|(_, i)| is_lost(&i.files[p].id)));
        let new: Vec<(&String, &Vec<u8>, String)> = changes
            .iter()
            .filter_map(|(p, b)| b.as_ref().map(|b| (p, b, sha256(b))))
            .filter(|(p, _, sha)| base.get(*p) != Some(sha))
            .collect();
        let gone: Vec<&String> = changes.iter().filter(|(p, b)| b.is_none() && base.contains_key(*p)).map(|(p, _)| p).collect();
        if new.is_empty() && gone.is_empty() {
            return Ok(Put::Done(base));
        }
        let (mut ids, googles) = self.drive.ids(new.len() + 1)?;
        let now = if googles > 0 { googles } else { crate::state::now() };
        let next = ids.pop().unwrap_or_default();
        let (id, mut index) = match head.clone() {
            Some((id, i)) => {
                let mut old = i.old.clone();
                old.push((id, now));
                (i.next.clone(), Index { seq: i.seq + 1, old, ..i })
            }
            None => {
                let first = match self.first.borrow().clone() {
                    Some(f) => f,
                    None => self.drive.ids(1)?.0.remove(0),
                };
                (first.clone(), Index { valerie: VERSION, seq: 1, first, next: String::new(), by: String::new(), files: BTreeMap::new(), old: vec![], swept: now })
            }
        };
        for p in gone.into_iter().chain(new.iter().map(|n| n.0)) {
            if let Some(f) = index.files.remove(p) {
                index.old.push((f.id, now));
            }
        }
        let pairs: Vec<_> = new.iter().zip(&ids).collect();
        // The ID was given out for this file alone, so "already there" is an earlier try that got through.
        let drive = &self.drive;
        let tried = Mutex::new(Vec::new());
        let forget = || {
            let tried: Vec<&String> = tried.lock().unwrap_or_else(|e| e.into_inner()).clone();
            let _ = side_by_side(&tried, |i| drive.delete(i));
        };
        let uploaded = side_by_side(&pairs, |((_, bytes, _), id)| {
            tried.lock().unwrap_or_else(|e| e.into_inner()).push(*id);
            drive.create(id, "file", bytes)
        });
        if let Err(e) = uploaded {
            forget();
            self.after_failure(&head, googles, &e);
            return Err(e);
        }
        for ((path, _, sha), id) in pairs {
            index.files.insert((*path).clone(), File { id: id.clone(), sha256: sha.clone() });
        }
        let expired: Vec<String> = index.old.iter().filter(|(_, at)| googles > 0 && at + DAY < now).take(200).map(|o| o.0.clone()).collect();
        index.old.retain(|(i, _)| !expired.contains(i));
        (index.next, index.by) = (next, crate::crypt::hex(&crate::crypt::random::<16>()));
        let sweeps = googles > 0 && index.swept + WEEK < now;
        if sweeps {
            index.swept = now;
        }
        // A computer that slept in the middle: by now the chain may have gone on for long.
        if started.elapsed().map_or(true, |e| e > LONGEST_PUT) {
            forget();
            return self.moved();
        }
        let sent = self.drive.create(&id, &name_of(index.seq, &index.first), &serde_json::to_vec(&index)?);
        if let Err(e) = &sent {
            self.after_failure(&head, googles, e);
        }
        if !sent? {
            // Taken: by another device, or by a try of ours whose answer got lost.
            match self.index(&id)? {
                Some(there) if there.by == index.by => {}
                there => {
                    // Only another device's index proves that nobody refers to these. Unread, it may be ours.
                    if there.is_some() {
                        forget();
                    }
                    return self.moved();
                }
            }
        }
        // From here on it's saved, and it stays: its ID can't be used twice, so a chain without it would end here for everybody.
        if index.seq == 1 {
            // Another device may have begun as well, and the list may take a moment to say so.
            self.drive.wait_a_little();
            if self.drive.list("index-").is_ok_and(|all| best_first(all).first().is_some_and(|b| b.1 != index.first)) {
                *self.first.borrow_mut() = None;
                return self.moved();
            }
        }
        let _ = side_by_side(&expired, |i| drive.delete(i));
        if sweeps {
            self.sweep(&id, &index, now);
        }
        let done = index.listing();
        self.remember(&id, &index);
        *self.seen.borrow_mut() = Some((Some((id, index)), Instant::now()));
        Ok(Put::Done(done))
    }
}

#[cfg(test)]
#[path = "cloud_google_tests.rs"]
mod tests;
