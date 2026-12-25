//! Opens Valerie again after a crash (`window.reopen_after_crash`). Nothing runs until then: when the system stops Valerie
//! for a mistake, a handler starts a small shell script, which waits for this process to be gone and opens the app. Quitting,
//! force quitting and being ended by the system for lack of memory don't count.
use std::ffi::{c_char, c_int, c_void, CString};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicI32, Ordering};
use std::sync::OnceLock;

/// Whether this start should leave the app in front where it is: Valerie wasn't there when it crashed.
pub fn behind() -> bool {
    static BEHIND: OnceLock<bool> = OnceLock::new();
    *BEHIND.get_or_init(|| {
        let behind = std::env::var_os("VALERIE_BEHIND").is_some();
        std::env::remove_var("VALERIE_BEHIND");
        behind
    })
}

/// At most this often in `WITHIN` seconds: a Valerie that keeps crashing stays closed.
const TIMES: usize = 3;
const WITHIN: u64 = 600;

/// $1 is the process, $2 the file that remembers when this happened, $3 the app, and the rest goes to `open`. Valerie only comes
/// to the front if it was there.
const SCRIPT: &str = r#"case $(/usr/bin/lsappinfo info -only pid "$(/usr/bin/lsappinfo front)") in *="$1") g=;; *) g="-g --env VALERIE_BEHIND=1";; esac
i=0; while kill -0 "$1" 2>/dev/null; do i=$((i+1)); [ $i -gt 600 ] && exit; sleep 0.1; done
date +%s >> "$2"; app=$3; shift 3; exec /usr/bin/open $g "$@" "$app""#;

/// Made beforehand: a process that's crashing can't allocate anything.
struct Ready {
    _own: Vec<CString>,
    args: Vec<*const c_char>,
    env: Vec<*const c_char>,
}
unsafe impl Send for Ready {}
unsafe impl Sync for Ready {}

static READY: OnceLock<Ready> = OnceLock::new();
static ON: AtomicBool = AtomicBool::new(false);
static PID: AtomicI32 = AtomicI32::new(0);

extern "C" {
    fn getpid() -> c_int;
    fn raise(sig: c_int) -> c_int;
    fn signal(sig: c_int, handler: usize) -> usize;
    fn sigaction(sig: c_int, new: *const Action, old: *mut c_void) -> c_int;
    fn posix_spawn(pid: *mut c_int, path: *const c_char, files: *const c_void, attributes: *const c_void, args: *const *const c_char, env: *const *const c_char) -> c_int;
}

#[repr(C)]
struct Action {
    handler: usize,
    mask: u32,
    flags: c_int,
}

fn times_file() -> PathBuf {
    crate::config::data_dir().join("reopened")
}

/// The times in the file that still count.
fn recent(text: &str, now: u64) -> Vec<u64> {
    text.lines().filter_map(|l| l.trim().parse().ok()).filter(|t| now.saturating_sub(*t) < WITHIN).collect()
}

/// From now on, a crash opens the app again.
pub fn after_a_crash(on: bool) {
    behind();
    if !on || crate::update::is_test_instance() && std::env::var_os("VALERIE_REOPEN_TEST").is_none() {
        return;
    }
    let Some(app) = crate::update::app_bundle() else { return };
    let before = recent(&std::fs::read_to_string(times_file()).unwrap_or_default(), crate::state::now());
    if before.is_empty() {
        let _ = std::fs::remove_file(times_file());
    }
    if before.len() >= TIMES {
        return crate::log::line("crash", format!("Valerie crashed and opened again {} times in the last {} minutes: next time it stays closed", before.len(), WITHIN / 60));
    }
    let Some(ready) = prepare(&app) else { return };
    unsafe {
        PID.store(getpid(), Ordering::Relaxed);
        if READY.set(ready).is_err() {
            return;
        }
        ON.store(true, Ordering::Relaxed);
        // SIGILL, SIGTRAP, SIGABRT, SIGFPE, SIGBUS and SIGSEGV; on a stack of its own, since the usual one may be what's full.
        let action = Action { handler: on_crash as extern "C" fn(c_int, *const [c_int; 3], *mut c_void) as usize, mask: 0, flags: 0x0001 | 0x0040 };
        for sig in [4, 5, 6, 8, 10, 11] {
            sigaction(sig, &action, std::ptr::null_mut());
        }
    }
}

fn prepare(app: &Path) -> Option<Ready> {
    let mut args = vec!["/bin/sh".to_string(), "-c".into(), SCRIPT.into(), "sh".into(), std::process::id().to_string(), times_file().to_string_lossy().into(), app.to_string_lossy().into()];
    // `open` passes nothing of this process on: a test copy's folders have to go with it, and then it's a second app.
    let own: Vec<String> = std::env::vars().filter(|(k, _)| k.starts_with("VALERIE_") && k != "VALERIE_BEHIND").map(|(k, v)| format!("{k}={v}")).collect();
    if !own.is_empty() {
        args.push("-n".into());
        args.extend(own.into_iter().flat_map(|v| ["--env".into(), v]));
    }
    let env = ["PATH=/usr/bin:/bin".to_string(), format!("HOME={}", std::env::var("HOME").unwrap_or_default())];
    let count = args.len();
    let own: Vec<CString> = args.into_iter().chain(env).map(CString::new).collect::<Result<_, _>>().ok()?;
    let list = |part: &[CString]| part.iter().map(|s| s.as_ptr()).chain([std::ptr::null()]).collect();
    Some(Ready { args: list(&own[..count]), env: list(&own[count..]), _own: own })
}

/// Valerie is quitting: what goes wrong from here on is no reason to open it.
pub fn no_more() {
    ON.store(false, Ordering::Relaxed);
}

/// Starts the script. Safe while crashing: it only makes system calls.
pub fn now() {
    let Some(r) = READY.get() else { return };
    unsafe {
        // Not for a child process between its fork and its program.
        if ON.swap(false, Ordering::Relaxed) && getpid() == PID.load(Ordering::Relaxed) {
            let mut pid = 0;
            posix_spawn(&mut pid, r.args[0], std::ptr::null(), std::ptr::null(), r.args.as_ptr(), r.env.as_ptr());
        }
    }
}

/// The crash itself goes on as it would have, with the system's report about it.
extern "C" fn on_crash(sig: c_int, info: *const [c_int; 3], _context: *mut c_void) {
    now();
    const SENT_BY_A_PROGRAM: c_int = 0x10001;
    unsafe {
        signal(sig, 0);
        // A mistake happens again when this returns. One that was sent doesn't.
        if sig == 6 || matches!((*info)[2], 0 | SENT_BY_A_PROGRAM) {
            raise(sig);
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn only_the_last_minutes_count() {
        assert_eq!(super::recent("1000\n1500\nx\n1700\n", 1800), [1500, 1700]);
        assert!(super::recent("", 1800).is_empty());
    }

    #[test]
    fn the_script_gets_the_process_and_the_app() {
        let r = super::prepare(std::path::Path::new("/Applications/My Valerie.app")).unwrap();
        let args: Vec<_> = r._own.iter().map(|a| a.to_string_lossy().into_owned()).collect();
        assert_eq!((args[4].as_str(), args[6].as_str()), (std::process::id().to_string().as_str(), "/Applications/My Valerie.app"));
        assert!(r.args.last().unwrap().is_null() && r.env.last().unwrap().is_null() && r.env.len() == 3);
        let ok = std::process::Command::new("/bin/sh").args(["-n", "-c", super::SCRIPT]).status().unwrap();
        assert!(ok.success());
    }
}
