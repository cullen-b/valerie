//! Valerie's optional Chromium engine: a small C interface around CEF, loaded by src/chromium.rs in Valerie.
//!
//! Valerie sends commands and gets events as JSON, so either side can learn a new one without breaking the other;
//! what an older side doesn't know it ignores. `ABI` changes only when the functions here do.
#![cfg(target_os = "macos")]

mod devtools;
mod full;
mod mac_app;
mod menu;
pub mod page;
mod pump;
mod view;

use cef::*;
use serde_json::Value;
use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::sync::OnceLock;

pub const ABI: c_int = 1;
pub const VERSION: &str = env!("CARGO_PKG_VERSION");

/// Valerie's side. `event` and `decide` are called on the main thread, `block` on any.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct Host {
    /// Something happened in a view.
    pub event: extern "C" fn(view: u64, json: *const c_char),
    /// A question that needs its answer now. The answer stays valid until the next question; null = no answer.
    pub decide: extern "C" fn(view: u64, json: *const c_char) -> *const c_char,
    /// Whether to block a request: its address, the page's address, and CEF's resource type.
    pub block: extern "C" fn(view: u64, url: *const c_char, page: *const c_char, kind: c_int) -> c_int,
}

extern "C" {
}

static HOST: OnceLock<Host> = OnceLock::new();
/// The folder with one folder per profile.
pub(crate) static DATA: OnceLock<String> = OnceLock::new();
/// The profile in use when Chromium started.
pub(crate) static MAIN: OnceLock<String> = OnceLock::new();

pub(crate) fn event(view: u64, v: Value) {
    if let (Some(h), Ok(s)) = (HOST.get(), CString::new(v.to_string())) {
        (h.event)(view, s.as_ptr());
    }
}

pub(crate) fn decide(view: u64, v: Value) -> Option<String> {
    let (h, s) = (HOST.get()?, CString::new(v.to_string()).ok()?);
    let answer = (h.decide)(view, s.as_ptr());
    (!answer.is_null()).then(|| unsafe { CStr::from_ptr(answer) }.to_string_lossy().into_owned())
}

pub(crate) fn blocked(view: u64, url: &str, page: &str, kind: c_int) -> bool {
    match (HOST.get(), CString::new(url), CString::new(page)) {
        (Some(h), Ok(url), Ok(page)) => (h.block)(view, url.as_ptr(), page.as_ptr(), kind) != 0,
        _ => false,
    }
}

pub(crate) fn json(text: *const c_char) -> Value {
    if text.is_null() {
        return Value::Null;
    }
    serde_json::from_slice(unsafe { CStr::from_ptr(text) }.to_bytes()).unwrap_or_default()
}

wrap_app! {
    struct Engine {
        config: std::sync::Arc<Value>,
    }

    impl App {
        fn on_before_command_line_processing(&self, _process_type: Option<&CefString>, command_line: Option<&mut CommandLine>) {
            let Some(c) = command_line else { return };
            // Valerie has its own; these would only cost memory or ask Google for things.
            for s in ["disable-component-update", "disable-background-networking", "disable-domain-reliability", "no-default-browser-check", "disable-sync", "no-first-run", "disable-chrome-login-prompt"] {
                c.append_switch(Some(&s.into()));
            }
            let mut off = String::from("MediaRouter,OptimizationHints,Translate,DialMediaRouteProvider,AcceptCHFrame");
            if let Some(folders) = full::switches(&self.config) {
                // The full browser's first profile, which it opens whatever `cache_path` says: the one in use, with its logins.
                if let Some(main) = self.config["main"].as_str().filter(|m| !m.is_empty()) {
                    c.append_switch_with_value(Some(&"profile-directory".into()), Some(&main.into()));
                }
                c.append_switch_with_value(Some(&"load-extension".into()), Some(&folders.as_str().into()));
                // The switch only counts without the first; the others keep a page ready for an address bar that nobody sees.
                c.append_switch(Some(&"disable-print-preview".into())); // it would open in the unseen window; the Mac's own panel doesn't
                off.push_str(",DisableLoadExtensionCommandLineSwitch,WebUIOmniboxPopup,WebUIOmniboxAimPopup,WebUIOmniboxFullPopup");
            }
            c.append_switch_with_value(Some(&"disable-features".into()), Some(&off.as_str().into()));
            for s in self.config["switches"].as_array().into_iter().flatten().filter_map(Value::as_str) {
                match s.split_once('=') {
                    Some((k, v)) => c.append_switch_with_value(Some(&k.into()), Some(&v.into())),
                    None => c.append_switch(Some(&s.into())),
                }
            }
        }

        fn browser_process_handler(&self) -> Option<BrowserProcessHandler> {
            Some(Main::new())
        }
    }
}

wrap_browser_process_handler! {
    struct Main;

    impl BrowserProcessHandler {
        fn on_schedule_message_pump_work(&self, delay_ms: i64) {
            pump::asked(delay_ms);
        }

        fn default_client(&self) -> Option<Client> {
            full::on().then(full::Stray::new)
        }

        fn on_context_initialized(&self) {
            view::ready();
        }

        fn on_already_running_app_relaunch(&self, _command_line: Option<&mut CommandLine>, _current_directory: Option<&CefString>) -> i32 {
            1 // another copy found this one's folder in use: never open a window of Chromium's own
        }
    }
}

#[no_mangle]
pub extern "C" fn valerie_chromium_abi() -> c_int {
    ABI
}

/// Being here says that `extensions` counts: Valerie runs with older versions of this too.
#[no_mangle]
pub extern "C" fn valerie_chromium_runs_extensions() -> c_int {
    1
}

/// Starts Chromium on the calling (main) thread. `config`: app (this component's .app folder), data (its data
/// folder), main (the folder in there of the profile in use), extensions (each with the id and folder of an unpacked one to run), keychain (its
/// keychain item's name, or "" to keep cookies the way WebKit does, without one), locale, languages (what sites hear), log, switches. 0 = started,
/// otherwise what failed.
///
/// # Safety
/// `config` is a C string of JSON; `host` points to a `Host` whose functions stay valid for good.
#[no_mangle]
pub unsafe extern "C" fn valerie_chromium_start(config: *const c_char, host: *const Host) -> c_int {
    let config = json(config);
    let Some(host) = host.as_ref() else { return 1 };
    if HOST.set(*host).is_err() {
        return 2; // it can start once per run
    }
    let text = |k: &str| config[k].as_str().unwrap_or_default().to_string();
    let app = text("app");
    let frameworks = format!("{app}/Contents/Frameworks");
    let framework = format!("{frameworks}/Chromium Embedded Framework.framework");
    let Ok(library) = CString::new(format!("{framework}/Chromium Embedded Framework")) else { return 3 };
    if load_library(Some(&*library.as_ptr())) != 1 {
        return 4;
    }
    let _ = api_hash(sys::CEF_API_VERSION_LAST, 0);
    mac_app::use_own_bundle(&app);
    mac_app::prepare();
    pump::start();
    let keychain = text("keychain");
    full::start(&config);
    let main = text("main");
    let data = text("data");
    let _ = DATA.set(data.clone());
    let _ = MAIN.set(main);
    let settings = Settings {
        browser_subprocess_path: format!("{frameworks}/Valerie Chromium Helper.app/Contents/MacOS/Valerie Chromium Helper").as_str().into(),
        framework_dir_path: framework.as_str().into(),
        main_bundle_path: app.as_str().into(),
        external_message_pump: 1,
        command_line_args_disabled: 1,
        root_cache_path: data.as_str().into(),
        cache_path: format!("{data}/none").as_str().into(),
        persist_session_cookies: 1,
        log_file: text("log").as_str().into(),
        log_severity: LogSeverity::ERROR,
        locale: text("locale").as_str().into(),
        accept_language_list: text("languages").as_str().into(),
        disable_signal_handlers: 1,
        keychain_service_name: keychain.as_str().into(),
        keychain_account_name: if keychain.is_empty() { "".into() } else { "Valerie".into() },
        ..Default::default()
    };
    let mut config = config;
    if keychain.is_empty() {
        match config["switches"].as_array_mut() {
            Some(s) => s.push("use-mock-keychain".into()),
            None => config["switches"] = serde_json::json!(["use-mock-keychain"]),
        }
    }
    let args = MainArgs::default();
    let mut engine = Engine::new(std::sync::Arc::new(config));
    let ok = mac_app::keeping_menu_and_delegate(|| keeping_signals(|| initialize(Some(&args), Some(&settings), Some(&mut engine), std::ptr::null_mut())));
    if ok != 1 {
        pump::stop();
        return 100 + get_exit_code();
    }
    pump::schedule(0);
    0
}

/// Chromium puts every signal back to what the system does with it, which loses Valerie's own "save and quit" on SIGTERM.
fn keeping_signals<T>(f: impl FnOnce() -> T) -> T {
    // macOS's struct sigaction: a function, a mask and flags.
    type Action = [u64; 2];
    extern "C" {
        fn sigaction(signal: c_int, new: *const Action, old: *mut Action) -> c_int;
    }
    let mut before = [None; 32];
    for (signal, was) in before.iter_mut().enumerate().skip(1) {
        let mut a: Action = [0; 2];
        *was = (unsafe { sigaction(signal as c_int, std::ptr::null(), &mut a) } == 0).then_some(a);
    }
    let result = f();
    for (signal, was) in before.iter().enumerate() {
        if let Some(a) = was {
            unsafe { sigaction(signal as c_int, a, std::ptr::null_mut()) };
        }
    }
    result
}

/// Makes a page inside `parent` (an NSView), filling it. `json`: url, headers, width, height, profile (a folder name
/// under the data folder, or "" for one that's gone with its last page), scripts ([[source, main_only]]), user_agent.
///
/// # Safety
/// `parent` is a live NSView that outlives the view; called on the main thread after a successful start.
#[no_mangle]
pub unsafe extern "C" fn valerie_chromium_open(id: u64, parent: *mut c_void, text: *const c_char) {
    view::open(id, parent, json(text));
}

/// Tells a view to do something: {"do": "load", "url": …} and so on (view.rs lists them).
///
/// # Safety
/// `text` is a C string of JSON.
#[no_mangle]
pub unsafe extern "C" fn valerie_chromium_send(id: u64, text: *const c_char) {
    view::send(id, json(text));
}

/// Closes a view. Its parent may go away right after.
#[no_mangle]
pub extern "C" fn valerie_chromium_close(id: u64) {
    view::close(id);
}

/// Closes every page and ends Chromium: cookies and storage are written. Valerie is quitting; it can't start again.
/// 0 = it ended properly. 1 = a page wouldn't close in 3 seconds: end the process with `_exit`, or it ends in a crash.
#[no_mangle]
pub extern "C" fn valerie_chromium_stop() -> c_int {
    static STOPPED: std::sync::Once = std::sync::Once::new();
    if HOST.get().is_none() || STOPPED.is_completed() {
        return 0;
    }
    STOPPED.call_once(|| {});
    let until = std::time::Instant::now() + std::time::Duration::from_secs(3);
    objc2::rc::autoreleasepool(|_| view::close_all());
    // A page is only gone once its view is freed, which an autorelease pool may put off: so one for each turn.
    let turn = || {
        objc2::rc::autoreleasepool(|_| do_message_loop_work());
        pump::let_the_loop_run(0.005); // its own windows close on a later turn of the main loop
    };
    while view::open_count() > 0 && std::time::Instant::now() < until {
        turn();
    }
    let clean = view::open_count() == 0;
    let cookies = objc2::rc::autoreleasepool(|_| if full::on() { view::write_cookies() } else { 0 });
    while view::cookies_written() < cookies && std::time::Instant::now() < until {
        turn();
    }
    view::forget_everything(); // Chromium waits for whatever still holds one of its objects
    for _ in 0..10 {
        turn();
    }
    pump::stop();
    if clean {
        shutdown();
    }
    !clean as c_int
}
