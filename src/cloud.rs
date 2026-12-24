//! Sync through a cloud that keeps plain files (iCloud, Google Drive) instead of a Git repo.
//! The design: docs/superpowers/specs/2026-12-24-icloud-and-google-sync-design.md
use anyhow::Result;
use std::collections::BTreeMap;

/// Every file in the cloud by its path, with a version that changes whenever its bytes do.
pub type Listing = BTreeMap<String, String>;

/// What a put did. `Moved`: another device changed something first and nothing was written, so look and merge again.
#[derive(Debug, PartialEq)]
pub enum Put {
    Done(Listing),
    Moved,
}

/// One cloud. Paths and bytes are those of the GitHub repo; calls block, so they run on sync's own thread.
pub trait Store {
    /// Names the account and the place in it; another answer than last time means starting over, not deletions.
    fn place(&self) -> Result<String>;
    /// An empty listing is a cloud that nothing was saved to yet (or that was wiped).
    fn list(&self) -> Result<Listing>;
    /// Each file with the version that its bytes belong to. A file that is gone is left out; any other trouble is an error.
    fn get(&self, paths: &[String]) -> Result<BTreeMap<String, (String, Vec<u8>)>>;
    /// Writes (`Some`) and deletes (`None`) all or nothing, only if each of these paths is still as in `seen`.
    fn put(&self, seen: &Listing, changes: &BTreeMap<String, Option<Vec<u8>>>, message: &str) -> Result<Put>;
}
