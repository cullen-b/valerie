//! Valerie's log: what went wrong and what happened (commands, agent tool calls, page loads, plugin messages), one
//! file a day in the data folder's `logs`, so people and agents can see why something failed after the fact. Files
//! older than `logs.keep_days` are removed; `logs.level` sets how much goes in.

use std::io::Write;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU8, Ordering};
use std::sync::Mutex;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

/// Days to keep (0 = no log files), the day last written, and the cached open log file handle.
static STATE: Mutex<Option<(u64, String, Option<std::fs::File>)>> = Mutex::new(None);
/// 0 = errors and messages only, 1 = also events, 2 = also every page load.
static LEVEL: AtomicU8 = AtomicU8::new(1);

pub fn dir() -> PathBuf {
    crate::config::data_dir().join("logs")
}

/// Start logging to files (until this runs, lines only go to stderr, which keeps tests out of the real log).
pub fn init(keep_days: u64) {
    *STATE.lock().unwrap_or_else(|e| e.into_inner()) = Some((keep_days, String::new(), None));
}

/// `logs.level`: errors | events | verbose.
pub fn set_level(level: &str) {
    LEVEL.store(match level { "errors" => 0, "verbose" => 2, _ => 1 }, Ordering::Relaxed);
}

/// Log something that happened (not a failure): kept at `logs.level` events or verbose.
pub fn event(area: &str, msg: impl std::fmt::Display) {
    if LEVEL.load(Ordering::Relaxed) >= 1 {
        line(area, msg);
    }
}

/// Log something frequent (every page load): kept only at `logs.level: verbose`.
pub fn verbose(area: &str, msg: impl std::fmt::Display) {
    if LEVEL.load(Ordering::Relaxed) >= 2 {
        line(area, msg);
    }
}

/// Log one line: `line("sync", format!("failed: {e}"))`. Also printed to stderr.
pub fn line(area: &str, msg: impl std::fmt::Display) {
    let (day, time) = now();
    let text = format!("{day}T{time}Z [{area}] {}", msg.to_string().replace('\n', "\n    "));
    eprintln!("valerie: {text}");
    let mut st = STATE.lock().unwrap_or_else(|e| e.into_inner());
    let Some((keep, last, file)) = st.as_mut() else { return };
    if *keep == 0 {
        return;
    }
    if *last != day || file.is_none() {
        if *last != day {
            #[cfg(test)]
            prune(*keep);
            #[cfg(not(test))]
            {
                let k = *keep;
                std::thread::spawn(move || prune(k));
            }
            *last = day.clone();
        }
        let _ = std::fs::create_dir_all(dir());
        *file = std::fs::OpenOptions::new().create(true).append(true).open(dir().join(format!("valerie-{day}.log"))).ok();
    }
    if let Some(f) = file.as_mut() {
        let _ = writeln!(f, "{text}");
    }
}

/// A file that exists while Valerie runs, so the next launch can tell the last run crashed or was force quit.
fn marker() -> PathBuf {
    crate::config::data_dir().join("running")
}

/// How the last run ended when it never quit.
pub struct Crash {
    /// Its version number ("0.1.488").
    pub version: String,
    /// It crashed before it had run for `HEALTHY_SECS`.
    pub early: bool,
}

/// The last run's crash, kept for the offer to send a ticket once the window is up.
static LAST_CRASH: std::sync::Mutex<Option<(String, String)>> = std::sync::Mutex::new(None);

/// The version and what crashed it (the crash report's summary, or ""), once.
pub fn take_last_crash() -> Option<(String, String)> {
    LAST_CRASH.lock().unwrap_or_else(|e| e.into_inner()).take()
}

/// A run that lasts this long without crashing counts as healthy (see `update::roll_back_if_crashing`).
pub const HEALTHY_SECS: u64 = 120;

/// At launch: log how the last run ended if it never quit (with the system's crash report when there is one), then
/// mark this run as running. The marker is "pid<TAB>version<TAB>shown version", plus "<TAB>ok" once healthy.
pub fn note_start(version: &str, shown: &str) -> Option<Crash> {
    let crash = std::fs::read_to_string(marker()).ok().map(|prev| {
        let f: Vec<&str> = prev.trim().split('\t').collect();
        let early = f.get(3) != Some(&"ok");
        let what = f.get(2).or(f.get(1)).copied().unwrap_or("an earlier version");
        let when = if early { format!("within {HEALTHY_SECS} seconds of starting") } else { "while running".into() };
        line("crash", format!("the last run ({what}) ended without quitting {when}: it crashed or was force quit"));
        #[allow(unused_mut)]
        let mut report = String::new();
        #[cfg(target_os = "macos")]
        if let Some(r) = f.first().and_then(|p| p.parse().ok()).and_then(crash_report) {
            line("crash", &r);
            report = r;
        }
        // A crash at launch, or one the system reported: not just the user force quitting it.
        if !report.is_empty() || early {
            *LAST_CRASH.lock().unwrap_or_else(|e| e.into_inner()) = Some((what.to_string(), report));
        }
        Crash { version: f.get(1).copied().unwrap_or_default().to_string(), early }
    });
    let _ = std::fs::write(marker(), format!("{}\t{version}\t{shown}", std::process::id()));
    crash
}

/// This run has lasted `HEALTHY_SECS`: a crash from now on isn't a crash at launch.
pub fn note_healthy() {
    if let Ok(m) = std::fs::read_to_string(marker()) {
        if !m.trim_end().ends_with("\tok") {
            let _ = std::fs::write(marker(), format!("{}\tok", m.trim_end()));
        }
    }
}

/// When Valerie quits normally.
pub fn note_quit() {
    #[cfg(target_os = "macos")]
    crate::reopen::no_more();
    let _ = std::fs::remove_file(marker());
}

/// The summary of macOS's crash report for process `pid`: what killed it, why, and where.
#[cfg(target_os = "macos")]
fn crash_report(pid: u64) -> Option<String> {
    let dir = PathBuf::from(std::env::var_os("HOME")?).join("Library/Logs/DiagnosticReports");
    for e in std::fs::read_dir(&dir).ok()?.flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        if !(name.starts_with("valerie") && name.ends_with(".ips")) {
            continue;
        }
        let Ok(text) = std::fs::read_to_string(e.path()) else { continue };
        let Some((_, body)) = text.split_once('\n') else { continue };
        let Ok(b) = serde_json::from_str::<serde_json::Value>(body) else { continue };
        if b["pid"].as_u64() != Some(pid) {
            continue;
        }
        let images = b["usedImages"].as_array().cloned().unwrap_or_default();
        let frames = |list: &serde_json::Value| -> Vec<String> {
            list.as_array().into_iter().flatten().filter_map(|f| {
                let image = images.get(f["imageIndex"].as_u64()? as usize)?["name"].as_str().unwrap_or("?").to_string();
                Some(format!("{image} {}", f["symbol"].as_str().unwrap_or("?")))
            }).take(16).collect()
        };
        let thread = &b["threads"][b["faultingThread"].as_u64().unwrap_or(0) as usize];
        let mut out = format!("{} ({}), report {}", b["exception"]["type"].as_str().unwrap_or("crash"), b["exception"]["signal"].as_str().unwrap_or(""), e.path().display());
        if let Some(why) = b.get("asi").filter(|a| !a.is_null()) {
            out.push_str(&format!("\nwhy: {why}"));
        }
        for (title, list) in [("thrown at", &b["lastExceptionBacktrace"]), ("crashed at", &thread["frames"])] {
            let f = frames(list);
            if !f.is_empty() {
                out.push_str(&format!("\n{title}:\n  {}", f.join("\n  ")));
            }
        }
        return Some(out);
    }
    None
}

fn prune(keep_days: u64) {
    let cutoff = SystemTime::now() - Duration::from_secs(keep_days * 86_400);
    for e in std::fs::read_dir(dir()).into_iter().flatten().flatten() {
        let old = e.metadata().and_then(|m| m.modified()).is_ok_and(|t| t < cutoff);
        if old && e.file_name().to_string_lossy().ends_with(".log") {
            let _ = std::fs::remove_file(e.path());
        }
    }
}

/// The newest log entries, oldest first: only `area` (a prefix, so "plugin" takes in "plugin:dark-reader"), only
/// entries containing `contains` (any case), only the last `since_minutes`; at most `limit` of them.
pub fn read(area: &str, contains: &str, since_minutes: Option<u64>, limit: usize) -> Vec<String> {
    let cutoff = since_minutes.map(|m| {
        let (d, t) = stamp(SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_secs().saturating_sub(m * 60));
        format!("{d}T{t}Z")
    });
    let needle = contains.to_lowercase();
    let mut files: Vec<PathBuf> = std::fs::read_dir(dir()).into_iter().flatten().flatten().map(|e| e.path())
        .filter(|p| p.file_name().is_some_and(|n| n.to_string_lossy().starts_with("valerie-") && n.to_string_lossy().ends_with(".log")))
        .collect();
    files.sort();
    let mut out: Vec<String> = Vec::new();
    for f in files.iter().rev() {
        let text = std::fs::read_to_string(f).unwrap_or_default();
        // An entry is its first line plus the indented lines after it.
        let mut entries: Vec<String> = Vec::new();
        for l in text.lines() {
            match entries.last_mut() {
                Some(e) if l.starts_with("    ") => {
                    e.push('\n');
                    e.push_str(l);
                }
                _ => entries.push(l.to_string()),
            }
        }
        let mut done = false;
        for e in entries.into_iter().rev() {
            if cutoff.as_ref().is_some_and(|c| e.as_str() < c.as_str()) {
                done = true;
                break;
            }
            let tag = e.split_once(" [").and_then(|(_, r)| r.split_once(']')).map_or("", |(a, _)| a);
            if (area.is_empty() || tag.starts_with(area)) && (needle.is_empty() || e.to_lowercase().contains(&needle)) {
                out.push(e);
                if out.len() >= limit {
                    done = true;
                    break;
                }
            }
        }
        if done {
            break;
        }
    }
    out.reverse();
    out
}

/// ("2026-10-18", "17:03:12") in UTC.
fn now() -> (String, String) {
    stamp(SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_secs())
}

/// A UTC time in seconds since 1970 as ("2026-10-18", "17:03:12").
pub fn stamp(secs: u64) -> (String, String) {
    let (days, rem) = ((secs / 86_400) as i64, secs % 86_400);
    // Days since 1970-01-01 to a calendar date (Howard Hinnant's civil_from_days).
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = yoe + era * 400 + i64::from(m <= 2);
    (format!("{y:04}-{m:02}-{d:02}"), format!("{:02}:{:02}:{:02}", rem / 3600, rem / 60 % 60, rem % 60))
}

#[cfg(test)]
mod tests {
    #[test]
    fn writes_and_prunes() {
        let _g = crate::config::TEST_DIRS.lock().unwrap_or_else(|e| e.into_inner());
        let data = std::env::temp_dir().join(format!("valerie-log-test-{}", crate::crypt::hex(&crate::crypt::random::<4>())));
        std::env::set_var("VALERIE_DATA_DIR", &data);
        std::fs::create_dir_all(super::dir()).unwrap();
        let stale = super::dir().join("valerie-2000-01-01.log");
        let f = std::fs::File::create(&stale).unwrap();
        f.set_modified(std::time::SystemTime::now() - std::time::Duration::from_secs(8 * 86_400)).unwrap();
        super::init(7);
        super::line("test", "first\nsecond");
        let (day, _) = super::now();
        let text = std::fs::read_to_string(super::dir().join(format!("valerie-{day}.log"))).unwrap_or_default();
        let pruned = !stale.exists();
        *super::STATE.lock().unwrap() = None;
        std::env::remove_var("VALERIE_DATA_DIR");
        let _ = std::fs::remove_dir_all(&data);
        assert!(text.contains("[test] first\n    second\n"), "{text:?}");
        assert!(pruned, "an 8-day-old log wasn't removed");
        assert_eq!(day.len(), 10);
    }

    #[test]
    fn reads_entries_by_area_and_text() {
        let _g = crate::config::TEST_DIRS.lock().unwrap_or_else(|e| e.into_inner());
        let data = std::env::temp_dir().join(format!("valerie-log-read-{}", crate::crypt::hex(&crate::crypt::random::<4>())));
        std::env::set_var("VALERIE_DATA_DIR", &data);
        std::fs::create_dir_all(super::dir()).unwrap();
        std::fs::write(super::dir().join("valerie-2026-10-17.log"), "2026-10-17T10:00:00Z [sync] old failure\n").unwrap();
        std::fs::write(super::dir().join("valerie-2026-10-18.log"),
            "2026-10-18T09:00:00Z [plugin:dark] TypeError: x\n    at line 3\n2026-10-18T09:01:00Z [mcp] click 12ms ok\n2026-10-18T09:02:00Z [plugin:dark] hello\n").unwrap();
        let plugin = super::read("plugin", "", None, 50);
        let errors = super::read("", "typeerror", None, 50);
        let last = super::read("", "", None, 2);
        let all = super::read("", "", None, 50);
        std::env::remove_var("VALERIE_DATA_DIR");
        let _ = std::fs::remove_dir_all(&data);
        assert_eq!(plugin.len(), 2, "{plugin:?}");
        assert_eq!(errors, vec!["2026-10-18T09:00:00Z [plugin:dark] TypeError: x\n    at line 3".to_string()]);
        assert_eq!(last.len(), 2);
        assert!(last[1].ends_with("hello"), "{last:?}");
        assert!(all[0].contains("old failure"), "oldest first: {all:?}");
    }
}
