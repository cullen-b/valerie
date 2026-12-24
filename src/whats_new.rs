//! What's New: the notes that come with each version (valerie://page/whats-new), and when the page opens by itself: in the
//! background, at most once a day, and only when a note is there that this computer hasn't had. The notes and the page are the
//! phone's too, which has the same rules in ios/ValerieKit/Sources/ValerieCore/WhatsNew.swift.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};

pub const PAGE: &str = "whats-new";
const NOTES: &str = include_str!("../ios/ValerieKit/Sources/ValerieUI/Resources/whats-new.json");
const DAY: u64 = 24 * 60 * 60;

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Note {
    pub id: String,
    pub date: String,
    pub on: Vec<String>,
    pub title: String,
    pub text: String,
}

/// `whats-new.json` in the data folder, which never syncs.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
struct Kept {
    /// Notes you had on screen.
    seen: Vec<String>,
    /// Notes that the page opened for, looked at or not: they never open it again.
    told: Vec<String>,
    /// When the page last opened by itself.
    opened: u64,
    /// The card about usage numbers was answered, or the setup asked.
    asked: bool,
}

impl Kept {
    fn everything(notes: &[Note], asked: bool) -> Kept {
        Kept { seen: ids(notes), told: ids(notes), opened: 0, asked }
    }

    /// The first run of a version that has this page. On a new install nothing is new; otherwise the newest day is.
    fn first(notes: &[Note], new_install: bool) -> Kept {
        let newest = notes.first().map(|n| n.date.as_str()).filter(|_| !new_install);
        let old: Vec<Note> = notes.iter().filter(|n| Some(n.date.as_str()) != newest).cloned().collect();
        Kept::everything(&old, new_install)
    }

    fn untold(&self, notes: &[Note]) -> bool {
        notes.iter().any(|n| !self.told.contains(&n.id) && !self.seen.contains(&n.id))
    }

    /// When the page may open by itself, if it has a reason to. A clock that was set back doesn't hold it up.
    fn due(&self, notes: &[Note], now: u64) -> Option<u64> {
        self.untold(notes).then(|| if self.opened > now { now } else { self.opened + DAY })
    }
}

pub fn is_page(url: &str) -> bool {
    url.strip_prefix("valerie://page/").and_then(|r| r.split(['?', '#', '/']).next()) == Some(PAGE)
}

fn ids(notes: &[Note]) -> Vec<String> {
    notes.iter().map(|n| n.id.clone()).collect()
}

fn notes() -> Vec<Note> {
    let all: Vec<Note> = serde_json::from_str(NOTES).unwrap_or_default();
    all.into_iter().filter(|n| n.on.iter().any(|o| o == "mac")).collect()
}

fn file() -> PathBuf {
    crate::config::data_dir().join("whats-new.json")
}

fn load(notes: &[Note], new_install: bool) -> Kept {
    let kept = match std::fs::read(file()) {
        Ok(b) => match serde_json::from_slice(&b) {
            Ok(k) => return k,
            // Unreadable: better no news than the same news twice.
            Err(e) => {
                crate::log::line("whats-new", format!("whats-new.json can't be read, starting it again: {e}"));
                Kept::everything(notes, true)
            }
        },
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Kept::first(notes, new_install),
        Err(e) => {
            crate::log::line("whats-new", format!("couldn't read whats-new.json: {e}"));
            return Kept::everything(notes, true);
        }
    };
    save(&kept);
    kept
}

fn save(k: &Kept) -> bool {
    let r = std::fs::write(file(), serde_json::to_vec(k).unwrap_or_default());
    if let Err(e) = &r {
        crate::log::line("whats-new", format!("couldn't save whats-new.json: {e}"));
    }
    r.is_ok()
}

/// A test copy that wants the page to open by itself, although nobody uses it.
pub fn testing() -> bool {
    std::env::var_os("VALERIE_WHATS_NEW_TEST").is_some()
}

/// Not worth a look before this time.
static NEXT: AtomicU64 = AtomicU64::new(0);

/// Called now and then while somebody uses Valerie: whether to open the page now. It says so once for the same notes.
pub fn opens_now(wanted: bool, new_install: bool, now: u64) -> bool {
    let released = option_env!("VALERIE_VERSION").is_some() && !crate::update::is_test_instance();
    if now < NEXT.load(Ordering::Relaxed) || !(released || testing()) {
        return false;
    }
    let notes = notes();
    let mut kept = load(&notes, new_install);
    let Some(at) = kept.due(&notes, now).filter(|_| wanted) else {
        // The notes only change with the app. The setting can change any time.
        NEXT.store(if wanted { u64::MAX } else { now + 600 }, Ordering::Relaxed);
        return false;
    };
    if now < at {
        NEXT.store(at, Ordering::Relaxed);
        return false;
    }
    kept.told = ids(&notes);
    kept.opened = now;
    NEXT.store(u64::MAX, Ordering::Relaxed);
    // Not remembered, it would open again at every start.
    save(&kept)
}

/// What the page shows. `may_ask`: the card about usage numbers may show, if it wasn't answered here.
pub fn for_page(new_install: bool, may_ask: bool) -> Value {
    let notes = notes();
    let kept = load(&notes, new_install);
    let list: Vec<Value> = notes.iter().map(|n| json!({ "id": n.id, "date": n.date, "title": n.title, "text": n.text, "isNew": !kept.seen.contains(&n.id) })).collect();
    json!({ "version": crate::update::current(), "device": if cfg!(target_os = "macos") { "Mac" } else { "computer" }, "ask": may_ask && !kept.asked, "notes": list })
}

/// The page is on screen.
pub fn seen() {
    let notes = notes();
    let mut kept = load(&notes, false);
    if ids(&notes).iter().any(|id| !kept.seen.contains(id)) {
        kept.seen = ids(&notes);
        kept.told = ids(&notes);
        save(&kept);
    }
}

/// The card was answered, whatever the answer.
pub fn asked() {
    let mut kept = load(&notes(), false);
    kept.asked = true;
    save(&kept);
}

#[cfg(test)]
mod tests {
    use super::*;

    fn some(list: &[(&str, &str)]) -> Vec<Note> {
        list.iter().map(|(id, date)| Note { id: id.to_string(), date: date.to_string(), on: vec!["mac".into()], title: "T".into(), text: "t".into() }).collect()
    }

    #[test]
    fn the_notes_are_well_formed() {
        let all: Vec<Note> = serde_json::from_str(NOTES).expect("whats-new.json");
        assert!(!all.is_empty());
        for (i, n) in all.iter().enumerate() {
            let d: Vec<&str> = n.date.split('-').collect();
            assert!(n.date.len() == 10 && d.len() == 3 && d.iter().all(|p| p.parse::<u32>().is_ok()), "{}: the date is YYYY-MM-DD", n.id);
            assert!(!n.id.is_empty() && n.id.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-'), "{:?}: small letters, digits and -", n.id);
            assert!(all[..i].iter().all(|o| o.id != n.id), "{} is there twice", n.id);
            assert!(i == 0 || all[i - 1].date >= n.date, "{}: the newest note goes first", n.id);
            assert!(!n.on.is_empty() && n.on.iter().all(|o| o == "mac" || o == "ios"), "{}: on is \"mac\", \"ios\" or both", n.id);
            assert!((1..=60).contains(&n.title.chars().count()), "{}: a title of up to 60 characters", n.id);
            assert!((1..=240).contains(&n.text.chars().count()), "{}: a text of up to 240 characters", n.id);
        }
    }

    #[test]
    fn a_new_install_has_no_news() {
        let notes = some(&[("b", "2026-12-24"), ("a", "2026-12-23")]);
        let k = Kept::first(&notes, true);
        assert!(k.asked && k.due(&notes, 1_000_000).is_none() && k.seen.len() == 2);
    }

    #[test]
    fn an_older_install_hears_of_the_newest_day_once() {
        let notes = some(&[("c", "2026-12-24"), ("b", "2026-12-24"), ("a", "2026-12-23")]);
        let mut k = Kept::first(&notes, false);
        assert!(!k.asked && k.seen == ["a"]);
        assert!(k.due(&notes, 1_000_000).unwrap() <= 1_000_000);
        // Told, but never looked at: still marked new on the page, and never opened again for it.
        k.told = ids(&notes);
        assert!(k.due(&notes, 9_000_000).is_none() && !k.seen.contains(&"c".to_string()));
    }

    #[test]
    fn at_most_once_a_day() {
        let old = some(&[("a", "2026-12-23")]);
        let new = some(&[("b", "2026-12-24"), ("a", "2026-12-23")]);
        let k = Kept { opened: 1_000_000, ..Kept::everything(&old, true) };
        assert_eq!(k.due(&new, 1_000_060), Some(1_000_000 + DAY));
        // The clock was set back.
        assert_eq!(k.due(&new, 500_000), Some(500_000));
        // A note that was taken out of the file brings nothing.
        assert!(Kept::everything(&new, true).due(&old, 2_000_000).is_none());
    }

    #[test]
    fn a_damaged_or_older_file_still_reads() {
        assert!(serde_json::from_slice::<Kept>(b"{\"seen\":[").is_err());
        assert_eq!(serde_json::from_str::<Kept>("{\"seen\":[\"a\"]}").unwrap().seen, ["a"]);
    }
}
