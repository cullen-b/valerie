//! Usage numbers, for people who opt in (`usage_numbers.share`, off unless you turn it on). This file is everything that
//! this computer sends for them: at most one small message on a day that you use Valerie. The counter that gets it is in
//! usage/, and the phone's side in ios/ValerieKit/Sources/ValerieCore/Usage.swift.
use crate::sync::DeviceTabs;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::io::Write;
use std::path::PathBuf;
use std::process::Stdio;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

pub const COUNTER: &str = "https://valerie-usage.cullenbaker.com/";
/// "This long ago, or longer."
const MOST: u64 = 30;
const TRY_AGAIN_SECS: u64 = 30 * 60;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Share {
    Nothing,
    WithoutId,
    WithId,
}

impl Share {
    /// Anything that isn't clearly a yes is a no.
    pub fn from(setting: &str) -> Share {
        match setting {
            "without_id" => Share::WithoutId,
            "with_id" => Share::WithId,
            _ => Share::Nothing,
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Share::Nothing => "nothing",
            Share::WithoutId => "without_id",
            Share::WithId => "with_id",
        }
    }
}

/// `usage.json` in the data folder, which never syncs.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
struct Kept {
    /// Random, made only once you opt in to an ID.
    id: Option<String>,
    /// The day of the last message, in days since 1970 (UTC).
    last: Option<u64>,
}

fn file() -> PathBuf {
    crate::config::data_dir().join("usage.json")
}

fn load() -> Kept {
    std::fs::read(file()).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
}

fn save(k: &Kept) {
    if let Err(e) = std::fs::write(file(), serde_json::to_vec(k).unwrap_or_default()) {
        crate::log::line("usage", format!("couldn't save usage.json: {e}"));
    }
}

fn is_id(s: &str) -> bool {
    s.len() == 32 && s.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

fn message(days: u64, id: Option<&str>) -> String {
    match id {
        Some(id) => format!(r#"{{"app":"mac","days":{days},"id":"{id}"}}"#),
        None => format!(r#"{{"app":"mac","days":{days}}}"#),
    }
}

fn forget(id: &str) -> String {
    format!(r#"{{"forget":"{id}"}}"#)
}

/// What to send now, if anything, and what to remember once it has arrived. `others`: IDs of your other devices.
fn next(share: Share, kept: &Kept, others: &[&str], day: u64) -> Option<(String, Kept)> {
    if let (Some(id), true) = (&kept.id, share != Share::WithId) {
        return Some((forget(id), Kept { id: None, ..kept.clone() }));
    }
    if share == Share::Nothing || kept.last == Some(day) {
        return None;
    }
    let id = (share == Share::WithId).then(|| shared_id(kept.id.as_deref(), others)).map(|id| id.unwrap_or_else(|| crate::crypt::hex(&crate::crypt::random::<16>())));
    let days = kept.last.map_or(0, |last| day.saturating_sub(last).clamp(1, MOST));
    Some((message(days, id.as_deref()), Kept { id, last: Some(day) }))
}

/// Your devices settle on one ID: the lowest that any of them has.
fn shared_id(own: Option<&str>, others: &[&str]) -> Option<String> {
    own.into_iter().chain(others.iter().copied()).filter(|s| is_id(s)).min().map(str::to_string)
}

static SENDING: AtomicBool = AtomicBool::new(false);
static TRIED: AtomicU64 = AtomicU64::new(0);
/// The day and choice for which there was nothing left to send, so that the file isn't read again and again.
static DONE: AtomicU64 = AtomicU64::new(0);

/// Somewhere to send to: only released copies of the Mac app count, and a test copy only sends where its test says.
fn counter() -> Option<String> {
    if crate::update::is_test_instance() {
        return std::env::var("VALERIE_USAGE_COUNTER").ok();
    }
    (cfg!(target_os = "macos") && option_env!("VALERIE_VERSION").is_some()).then(|| COUNTER.to_string())
}

/// Called now and then. `in_use`: somebody is using Valerie right now.
pub fn check(setting: &str, devices: &[DeviceTabs], in_use: bool, now: u64) {
    let share = Share::from(setting);
    let done = now / 86400 * 4 + share as u64;
    if DONE.load(Ordering::Relaxed) == done || SENDING.load(Ordering::Relaxed) || now < TRIED.load(Ordering::Relaxed) + TRY_AGAIN_SECS {
        return;
    }
    if !in_use && share == Share::WithId {
        return;
    }
    let kept = load();
    let others: Vec<&str> = devices.iter().filter_map(|d| d.usage_id.as_deref()).collect();
    let Some((text, then)) = next(share, &kept, &others, now / 86400) else { return DONE.store(done, Ordering::Relaxed) };
    // Opting out goes through at any time; being counted takes somebody who uses Valerie.
    if !in_use && !text.contains("forget") {
        return;
    }
    let Some(url) = counter() else { return };
    TRIED.store(now, Ordering::Relaxed);
    SENDING.store(true, Ordering::Relaxed);
    std::thread::spawn(move || {
        match send(&url, &text) {
            Ok(()) => {
                save(&then);
                TRIED.store(0, Ordering::Relaxed);
                crate::log::line("usage", if text.contains("forget") { "asked the counter to forget the ID" } else { "counted for today" });
            }
            Err(e) => crate::log::line("usage", format!("couldn't reach the counter, trying again later: {e}")),
        }
        SENDING.store(false, Ordering::Relaxed);
    });
}

/// You chose something else: don't wait to try.
pub fn chosen() {
    TRIED.store(0, Ordering::Relaxed);
}

/// The message goes in through stdin, so that the ID isn't in the list of running programs. `-q`: your own curl settings
/// (which could add headers) don't apply.
fn send(url: &str, text: &str) -> Result<(), String> {
    let args = ["-q", "-fsS", "--max-time", "20", "-A", "Valerie", "-H", "Content-Type: application/json", "--data-binary", "@-", url];
    let mut c = crate::platform::command("curl").args(args).stdin(Stdio::piped()).stdout(Stdio::null()).stderr(Stdio::piped()).spawn().map_err(|e| e.to_string())?;
    if let Some(mut i) = c.stdin.take() {
        i.write_all(text.as_bytes()).map_err(|e| e.to_string())?;
    }
    let out = c.wait_with_output().map_err(|e| e.to_string())?;
    if out.status.success() { Ok(()) } else { Err(String::from_utf8_lossy(&out.stderr).trim().to_string()) }
}

/// For the encrypted file that only your own devices can open.
pub fn id_to_sync(setting: &str) -> Option<String> {
    if Share::from(setting) == Share::WithId { load().id } else { None }
}

/// What the welcome guide shows: your choice, and the messages word for word.
pub fn for_guide(setting: &str, ask: bool) -> Value {
    let kept = load();
    let id = kept.id.clone().unwrap_or_else(|| "8f14e45fceea167a5a36dedd4bea2543".into());
    json!({ "ask": ask, "share": Share::from(setting).name(), "counter": COUNTER, "own_id": kept.id.is_some(),
        "without_id": message(3, None), "with_id": message(3, Some(&id)), "forget": forget(&id) })
}

#[cfg(test)]
mod tests {
    use super::*;

    const A: &str = "0000000000000000000000000000000a";
    const B: &str = "0000000000000000000000000000000b";

    fn kept(id: Option<&str>, last: Option<u64>) -> Kept {
        Kept { id: id.map(Into::into), last }
    }

    #[test]
    fn sends_nothing_unless_you_opt_in() {
        for s in ["nothing", "", "off", "false", "yes", "true", "id"] {
            assert_eq!(next(Share::from(s), &Kept::default(), &[A], 100), None, "{s}");
        }
        let d: crate::config::Config = crate::config::Config::parse("").unwrap();
        assert_eq!(Share::from(&d.usage_numbers.share), Share::Nothing);
    }

    #[test]
    fn one_message_a_day_with_only_what_it_says() {
        let (m, k) = next(Share::WithoutId, &Kept::default(), &[A], 100).unwrap();
        assert_eq!((m.as_str(), &k), (r#"{"app":"mac","days":0}"#, &kept(None, Some(100))));
        assert_eq!(next(Share::WithoutId, &k, &[], 100), None);
        assert_eq!(next(Share::WithoutId, &k, &[], 103).unwrap().0, r#"{"app":"mac","days":3}"#);
        assert_eq!(next(Share::WithoutId, &k, &[], 500).unwrap().0, r#"{"app":"mac","days":30}"#);
        // The clock went back: still not somebody new.
        assert_eq!(next(Share::WithoutId, &k, &[], 90).unwrap().0, r#"{"app":"mac","days":1}"#);
    }

    #[test]
    fn devices_settle_on_one_random_id() {
        let (m, k) = next(Share::WithId, &Kept::default(), &[], 100).unwrap();
        let id = k.id.clone().unwrap();
        assert!(is_id(&id) && m == format!(r#"{{"app":"mac","days":0,"id":"{id}"}}"#));
        assert_ne!(next(Share::WithId, &Kept::default(), &[], 100).unwrap().1.id.unwrap(), id);
        assert_eq!(next(Share::WithId, &kept(Some(B), Some(99)), &["me@example.com", A], 100).unwrap().1.id.as_deref(), Some(A));
        assert_eq!(next(Share::WithId, &kept(Some(A), Some(99)), &[B], 100).unwrap().1.id.as_deref(), Some(A));
    }

    /// Word for word what reaches the counter, headers too.
    #[test]
    fn the_request_says_nothing_else() {
        use std::io::Read;
        let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let at = l.local_addr().unwrap();
        let got = std::thread::spawn(move || {
            let (mut s, _) = l.accept().unwrap();
            let (mut all, mut b) = (String::new(), [0u8; 4096]);
            while !all.ends_with('}') {
                let n = s.read(&mut b).unwrap();
                all.push_str(std::str::from_utf8(&b[..n]).unwrap());
            }
            s.write_all(b"HTTP/1.1 204 No Content\r\n\r\n").unwrap();
            all
        });
        let text = message(3, Some(A));
        send(&format!("http://{at}/"), &text).unwrap();
        let want = format!("POST / HTTP/1.1\r\nHost: {at}\r\nUser-Agent: Valerie\r\nAccept: */*\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{text}", text.len());
        assert_eq!(got.join().unwrap(), want);
    }

    #[test]
    fn opting_out_takes_the_id_back() {
        for s in [Share::Nothing, Share::WithoutId] {
            let (m, k) = next(s, &kept(Some(A), Some(100)), &[], 100).unwrap();
            assert_eq!((m, &k), (format!(r#"{{"forget":"{A}"}}"#), &kept(None, Some(100))));
            assert_eq!(next(s, &k, &[], 100), None);
        }
    }
}
