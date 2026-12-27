//! A page that Chromium shows. It's a WebKit view that never loads anything itself: a subclass of wry's, with Chromium's
//! view inside it, that answers what Valerie asks a page (its address, scripts, pictures, history) from Chromium. The
//! rest of Valerie keeps treating it as any other page. What talks to Chromium itself is in chromium/ (a library with a
//! few C functions that take JSON); it's loaded when the first such page opens.
#[path = "chromium_gestures.rs"]
pub mod gestures;
#[path = "chromium_drops.rs"]
mod drops;

use crate::app::chromium_ui::from_page;
use crate::app::local_sign_in::SignIn;
use crate::app::{Target, UserEvent};
use block2::{Block, RcBlock};
use objc2::rc::Retained;
use objc2::runtime::{AnyClass, AnyObject, Bool, ClassBuilder, Sel};
use objc2::{class, msg_send, sel, ClassType};
use objc2_foundation::{NSPoint, NSRect, NSSize, NSString};
use serde_json::{json, Value};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::ffi::{c_char, c_int, c_void, CStr, CString};
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, Ordering::Relaxed};
use std::sync::{Mutex, OnceLock};

/// What Valerie decides about a page, the same way as for its WebKit pages (`App::page_builder` makes both).
pub struct Handlers {
    pub target: Target,
    pub profile: String,
    /// Only one the person chose; Chromium's own otherwise.
    pub user_agent: Option<String>,
    pub send: Box<dyn Fn(UserEvent)>,
    /// False: don't go there.
    pub navigate: Rc<dyn Fn(String) -> bool>,
    /// For its pop-ups: `projects.sign_ins_come_back`.
    pub sign_ins_come_back: bool,
    /// The size of a window of its own. None: Valerie opened it as a tab, or blocked it.
    pub popup: Rc<dyn Fn(&str, Option<(f64, f64)>, bool) -> Option<(f64, f64)>>,
    pub permission: std::sync::Arc<dyn Fn(wry::PermissionKind) -> wry::PermissionResponse + Send + Sync>,
    pub download: Rc<dyn Fn(String, &mut std::path::PathBuf) -> bool>,
    pub downloaded: Rc<dyn Fn(String, Option<std::path::PathBuf>, bool)>,
    /// The site's login from WebKit, put in place before the page loads.
    pub cookies: Vec<Value>,
    /// Every site opens here: the profile's first page brings all of WebKit's logins along.
    pub bring_logins: bool,
    /// A site's first page here finds what the site keeps in WebKit's localStorage: many keep the login there.
    pub bring_storage: bool,
}

type Reply = Box<dyn FnOnce(Result<Value, String>)>;

struct Page {
    id: u64,
    view: *mut AnyObject,
    on: Handlers,
    open: Cell<bool>,
    url: RefCell<String>,
    title: RefCell<String>,
    loading: Cell<bool>,
    back: Cell<bool>,
    forward: Cell<bool>,
    zoom: Cell<f64>,
    dark: Cell<bool>,
    devtools: Cell<bool>,
    camera: Cell<bool>,
    microphone: Cell<bool>,
    /// While a page's element fills the window: where the view was, and whether the window went full screen for it.
    full: RefCell<Option<(NSRect, bool)>>,
    waiting: RefCell<HashMap<i64, Reply>>,
    /// The tab's history: its entries (number, title, address) and which one shows.
    history: RefCell<(Vec<(i64, String, String)>, usize)>,
    /// Hosts whose ad filters are in the page, and their scripts' ids in Chromium.
    filters: RefCell<HashMap<String, Option<String>>>,
    /// The host of its first page, whose filters came with the view and stay in it.
    first_host: RefCell<String>,
    /// Streaming mode's script here, by Chromium's name for it.
    cover: RefCell<Option<String>>,
    /// An empty page shows first, while a login is brought along: what it says about itself isn't passed on.
    blank_first: Cell<bool>,
    /// Set once that blank page is there: while it's still being made, Chromium can lose its answer about one, and the real
    /// page would never load.
    first_cookies: RefCell<Option<Vec<Value>>>,
    first_headers: RefCell<Vec<(String, String)>>,
    /// The site that was last given a name and password, until a page loads: asking again means they were wrong.
    signed_in: RefCell<String>,
    /// The address that didn't load and the page that says so, until Chromium's own page about it is there to be replaced.
    failed: RefCell<Option<(String, String)>>,
    /// Held while the tab waits for a server on this computer to start; letting go ends the wait.
    awaits: RefCell<Option<std::sync::Arc<()>>>,
    /// The process that the page is in, 0 if Chromium's side doesn't say, and those of frames that aren't in it.
    process: Cell<u32>,
    frame_processes: RefCell<Vec<u32>>,
    /// The site whose localStorage is on its way along from WebKit, and the script that does it, by Chromium's name for it.
    storage: RefCell<Option<(String, Option<String>)>>,
    /// How often an agent has done something here: the last time ends the pretended focus.
    agent_acts: Cell<u64>,
    /// Its tab is closing and the page may object. Closing it again then does so.
    closing: Cell<bool>,
    /// How far the page is scrolled, as of the last time it stopped.
    scroll: Cell<(f64, f64)>,
    /// Where the tab had been before Chromium opened this page (tabs.keep_back_history).
    been: RefCell<Been>,
    /// Fingers pinched here since "Actual Size".
    pinched: Cell<bool>,
}

/// The pages around the ones in Chromium's own history. Chromium takes no history from outside, so going to one of these
/// opens its address and starts that history anew there.
#[derive(Default)]
struct Been {
    /// Titles and addresses, oldest first.
    before: Vec<(String, String)>,
    after: Vec<(String, String)>,
    /// One of these is on its way: Chromium's own history still has the page that's being left.
    going: bool,
    /// How far down the page was.
    scroll: Option<(f64, f64)>,
}

/// A pop-up window that a page opened. Chromium makes and closes the window itself.
struct Popup {
    /// The page it belongs to.
    opener: u64,
    /// What agents and the rest of Valerie call it.
    id: u64,
    url: String,
    title: String,
    sign_in: Option<Rc<SignIn>>,
    waiting: HashMap<i64, Reply>,
    /// Streaming mode's script in it, as Chromium numbers them.
    cover: Option<String>,
}

thread_local! {
    static PAGES: RefCell<HashMap<u64, Rc<Page>>> = RefCell::new(HashMap::new());
    /// The handlers of the view that's being built right now.
    static NEXT: RefCell<Option<Handlers>> = const { RefCell::new(None) };
    static CALLS: Cell<i64> = const { Cell::new(1) };
    static IDS: Cell<u64> = const { Cell::new(1) };
    /// Pop-up windows by Chromium's number.
    static POPUPS: RefCell<HashMap<u64, Popup>> = RefCell::new(HashMap::new());
    /// Frames of another site, which Chromium keeps in processes of their own, by page: how to reach each while streaming
    /// mode is on (its DevTools session, after those of the frames around it).
    static FRAMES: RefCell<HashMap<u64, Vec<Vec<String>>>> = RefCell::new(HashMap::new());
}

// ---------------------------------------------------------------- the library

#[repr(C)]
struct Host {
    event: extern "C" fn(u64, *const c_char),
    decide: extern "C" fn(u64, *const c_char) -> *const c_char,
    block: extern "C" fn(u64, *const c_char, *const c_char, c_int) -> c_int,
}

struct Library {
    open: unsafe extern "C" fn(u64, *mut c_void, *const c_char),
    send: unsafe extern "C" fn(u64, *const c_char),
    close: extern "C" fn(u64),
    stop: extern "C" fn() -> c_int,
}

extern "C" {
    fn dlopen(path: *const c_char, mode: c_int) -> *mut c_void;
    fn dlsym(handle: *mut c_void, name: *const c_char) -> *mut c_void;
    fn dlerror() -> *const c_char;
    fn _exit(code: c_int) -> !;
}

/// What the library's functions look like; one that says another number was made for another Valerie.
const ABI: c_int = 1;
static LIBRARY: OnceLock<Option<Library>> = OnceLock::new();

/// False once it failed to start in this run.
pub fn usable() -> bool {
    !matches!(LIBRARY.get(), Some(None))
}

/// Loads and starts Chromium once a run. False when that failed (the log says why): pages then open in WebKit.
/// `profile`: the one in use.
pub fn start(profile: &str) -> bool {
    LIBRARY
        .get_or_init(|| {
            let began = std::time::Instant::now();
            match unsafe { load(profile) } {
                Ok(l) => {
                    crate::log::line("chromium", format!("started in {} ms", began.elapsed().as_millis()));
                    // Reading the ad filters takes a moment, and pages ask for them as they load.
                    std::thread::spawn(|| {
                        crate::blocking::page_script("https://example.com/", true);
                        FILTERS_READ.store(true, Relaxed);
                    });
                    gestures::watch();
                    drops::watch();
                    Some(l)
                }
                Err(e) => {
                    crate::log::line("chromium", format!("couldn't start: {e}"));
                    None
                }
            }
        })
        .is_some()
}

pub fn running() -> bool {
    matches!(LIBRARY.get(), Some(Some(_)))
}

static FILTERS_READ: AtomicBool = AtomicBool::new(false);

unsafe fn load(profile: &str) -> Result<Library, String> {
    let (version, app) = crate::chromium::installed().ok_or("it isn't installed")?;
    let path = CString::new(app.join("Contents/Frameworks/libvalerie_chromium.dylib").to_string_lossy().as_bytes()).map_err(|e| e.to_string())?;
    crate::early_zone::before_loading();
    let lib = dlopen(path.as_ptr(), 5); // now, and only for us
    if lib.is_null() {
        return Err(CStr::from_ptr(dlerror()).to_string_lossy().into_owned());
    }
    let find = |name: &CStr| {
        let p = dlsym(lib, name.as_ptr());
        if p.is_null() { Err(format!("version {version} has no {name:?}")) } else { Ok(p) }
    };
    let abi: extern "C" fn() -> c_int = std::mem::transmute(find(c"valerie_chromium_abi")?);
    if abi() != ABI {
        return Err(format!("version {version} was made for another Valerie"));
    }
    let start: unsafe extern "C" fn(*const c_char, *const Host) -> c_int = std::mem::transmute(find(c"valerie_chromium_start")?);
    let library = Library {
        open: std::mem::transmute(find(c"valerie_chromium_open")?),
        send: std::mem::transmute(find(c"valerie_chromium_send")?),
        close: std::mem::transmute(find(c"valerie_chromium_close")?),
        stop: std::mem::transmute(find(c"valerie_chromium_stop")?),
    };
    let data = crate::chromium::profiles();
    // Chromium only keeps a profile on disk under the folder's real path.
    let data = std::fs::create_dir_all(&data).and_then(|_| data.canonicalize()).map_err(|e| e.to_string())?;
    // Cookies are encrypted with a key in the Keychain, as Chrome does. Copies built here have a new signature each time,
    // and the Keychain would ask about every one of them.
    let released = option_env!("VALERIE_VERSION").is_some() && !crate::update::is_test_instance();
    let main = if profile.is_empty() { String::new() } else { crate::chromium::profile_folder(profile) };
    // Versions before 156.0.35.2 can't run extensions.
    let extensions = if find(c"valerie_chromium_runs_extensions").is_ok() { crate::chromium_extensions::start() } else { json!([]) };
    if extensions != json!([]) {
        crate::native_host::for_chromium(&data, crate::extensions::NATIVE_APPS.load(Relaxed));
    }
    let config = json!({
        "app": app, "data": data, "keychain": if released { "Valerie Chromium Safe Storage" } else { "" }, "locale": "en-US", "languages": languages(&preferred_language()),
        "log": crate::config::data_dir().join("logs/chromium.log"),
        "main": main, "extensions": extensions, "native_apps": crate::extensions::NATIVE_APPS.load(Relaxed), "switches": ["autoplay-policy=no-user-gesture-required"], // as in WebKit; content.js holds back tabs out of sight
    });
    let config = CString::new(config.to_string()).map_err(|e| e.to_string())?;
    static HOST: Host = Host { event, decide, block };
    match start(config.as_ptr(), &HOST) {
        0 => Ok(library),
        code => Err(format!("version {version} said {code}")),
    }
}

/// Valerie is quitting: Chromium writes its cookies and storage and ends.
pub fn stop() {
    static STOPPED: AtomicBool = AtomicBool::new(false);
    let Some(Some(l)) = LIBRARY.get() else { return };
    if STOPPED.swap(true, Relaxed) {
        return;
    }
    // Their views stay until the app is gone, and mustn't ask for anything now.
    drop(PAGES.take());
    if (l.stop)() != 0 {
        crate::log::line("chromium", "a page wouldn't close; ended without waiting for it");
        unsafe { _exit(0) }
    }
}

fn library() -> Option<&'static Library> {
    LIBRARY.get().and_then(Option::as_ref)
}

fn tell(id: u64, command: Value) {
    if let (Some(l), Ok(text)) = (library(), CString::new(command.to_string())) {
        unsafe { (l.send)(id, text.as_ptr()) };
    }
}

/// One DevTools protocol call. `done` hears its result; an Err says why it failed or that the page closed.
fn call(page: &Page, method: &str, params: Value, done: impl FnOnce(Result<Value, String>) + 'static) {
    let n = CALLS.with(|c| c.replace(c.get() + 1));
    page.waiting.borrow_mut().insert(n, Box::new(done));
    tell(page.id, json!({ "do": "cdp", "req": n, "method": method, "params": params }));
}

/// The Mac's first language, as "zh-Hans-CN".
fn preferred_language() -> String {
    unsafe {
        let all: This = msg_send![class!(NSLocale), preferredLanguages];
        text(msg_send![all, firstObject])
    }
}

/// What sites hear of it, as WebKit's pages tell them: "de-DE,de".
fn languages(preferred: &str) -> String {
    let mut parts: Vec<&str> = preferred.split(['-', '_']).filter(|p| !p.is_empty()).collect();
    if parts.first() == Some(&"zh") && !parts.iter().skip(1).any(|p| p.len() < 4) {
        parts.push(if parts.contains(&"Hant") { "TW" } else { "CN" });
    }
    let base = parts.first().copied().unwrap_or("en").to_string();
    parts.retain(|p| p.len() < 4); // not how it's written: "Hans"
    match parts.len() {
        0 | 1 if base == "en" => "en-US,en".into(),
        0 | 1 => base,
        _ => format!("{},{base}", parts.join("-")),
    }
}

/// Asks a page that may be leaving; `js` gives a string. False for a page of WebKit's.
pub fn ask_now(wv: &wry::WebView, js: &str, done: impl FnOnce(String) + 'static) -> bool {
    use wry::WebViewExtMacOS;
    let Some(p) = of(Retained::as_ptr(&wv.webview()) as *mut AnyObject) else { return false };
    let n = CALLS.with(|c| c.replace(c.get() + 1));
    p.waiting.borrow_mut().insert(n, Box::new(move |r| done(r.ok().and_then(|r| r["value"].as_str().map(str::to_string)).unwrap_or_default())));
    tell(p.id, json!({ "do": "ask", "req": n, "js": js }));
    true
}

/// The number of the question that an "answer" or "frames" event is for, and what it says.
fn answered(v: &Value) -> (i64, Value) {
    let said = if v["on"] == "frames" { v.clone() } else { serde_json::from_str(v["msg"].as_str().unwrap_or_default()).unwrap_or_default() };
    (said["req"].as_i64().unwrap_or(-1), said)
}

/// Asks a page or a pop-up window by its number here. False when it's gone.
fn ask(id: u64, mut command: Value, done: Reply) -> bool {
    let n = CALLS.with(|c| c.replace(c.get() + 1));
    command["req"] = json!(n);
    let there = match page(id) {
        Some(p) => p.waiting.borrow_mut().insert(n, done).is_none(),
        None => POPUPS.with_borrow_mut(|p| p.get_mut(&id).is_some_and(|p| p.waiting.insert(n, done).is_none())),
    };
    if there {
        tell(id, command);
    }
    there
}

/// The number of a view's page here. None: WebKit shows it.
pub fn number(view: *mut AnyObject) -> Option<u64> {
    of(view).map(|p| p.id)
}

/// Runs a script that gives a string in a frame (`frames` names them); None when it gave none, or the frame is gone.
pub fn run_in_frame(id: u64, frame: &str, js: &str, done: impl FnOnce(Option<String>) + 'static) {
    ask(id, json!({ "do": "ask", "frame": frame, "js": js }), Box::new(move |r| done(r.ok().and_then(|r| r["value"].as_str().map(str::to_string)))));
}

/// How long frames get to answer when all are asked: one that's stuck mustn't keep the rest waiting.
const FRAMES_WAIT: i64 = 500;

type Said = Vec<Option<String>>;

/// How many answers are still to come, those that came, and who waits for them.
type Asked = Rc<RefCell<(usize, Said, Option<Box<dyn FnOnce(Said)>>)>>;

fn finish(asked: &Asked) {
    let (said, done) = {
        let mut a = asked.borrow_mut();
        (std::mem::take(&mut a.1), a.2.take())
    };
    if let Some(done) = done {
        done(said);
    }
}

/// Runs a script in the page itself (None) and in frames of it. What each gave comes back in the same order.
pub fn ask_in(id: u64, places: &[Option<String>], js: &str, done: impl FnOnce(Said) + 'static) {
    let state: Asked = Rc::new(RefCell::new((places.len(), vec![None; places.len()], Some(Box::new(done)))));
    if places.is_empty() {
        return finish(&state);
    }
    for (i, place) in places.iter().enumerate() {
        let state = state.clone();
        let mut command = json!({ "do": "ask", "js": js });
        if let Some(name) = place {
            command["frame"] = json!(name);
        }
        ask(id, command, Box::new(move |r| {
            let last = {
                let mut s = state.borrow_mut();
                if let Some(at) = s.1.get_mut(i) {
                    *at = r.ok().and_then(|r| r["value"].as_str().map(str::to_string));
                }
                s.0 -= 1;
                s.0 == 0
            };
            if last {
                finish(&state);
            }
        }));
    }
    crate::platform::later(FRAMES_WAIT, move || finish(&state));
}

/// The frames in a page, as their name and address, in the page's order. Empty also with a Chromium that is older than this.
pub fn frames(id: u64, done: impl FnOnce(Vec<(String, String)>) + 'static) {
    // Where a frame sits: its place among its parent's frames, from the page inwards. Pages may ask that of any window.
    const PLACE: &str = "(() => { const at = []; for (let w = window; w !== w.parent; w = w.parent) { let i = 0; while (i < w.parent.length && w.parent[i] !== w) i++; at.unshift(i); } return at.join(); })()";
    let done = Rc::new(Cell::new(Some(done)));
    let heard = done.clone();
    let there = ask(id, json!({ "do": "frames" }), Box::new(move |r| {
        let Some(done) = heard.take() else { return };
        let all: Vec<(String, String)> = r.iter().flat_map(|r| r["frames"].as_array().into_iter().flatten())
            .filter_map(|f| Some((f["name"].as_str()?.to_string(), f["url"].as_str()?.to_string()))).take(60).collect();
        let places: Vec<_> = all.iter().map(|(name, _)| Some(name.clone())).collect();
        ask_in(id, &places, PLACE, move |said| {
            let place = |s: &Option<String>| -> Vec<usize> { s.as_deref().map_or(vec![usize::MAX], |s| s.split(',').map(|n| n.parse().unwrap_or(usize::MAX)).collect()) };
            let mut all: Vec<_> = all.into_iter().zip(said).collect();
            all.sort_by_key(|(_, s)| place(s));
            done(all.into_iter().map(|(f, _)| f).collect());
        });
    }));
    let late = move || {
        if let Some(done) = done.take() {
            done(vec![]);
        }
    };
    if there { crate::platform::later(FRAMES_WAIT, late) } else { late() }
}

fn say(page: &Page, method: &str, params: Value) {
    let method_name = method.to_string();
    call(page, method, params, move |r| {
        if let Err(e) = r {
            crate::log::verbose("chromium", format!("{method_name}: {e}"));
        }
    });
}

// ---------------------------------------------------------------- what Chromium says

fn page(id: u64) -> Option<Rc<Page>> {
    PAGES.with_borrow(|p| p.get(&id).cloned())
}

/// The page whose rules a view follows: itself, or for a pop-up window the page that opened it.
fn page_or_opener(id: u64) -> Option<Rc<Page>> {
    page(POPUPS.with_borrow(|p| p.get(&id).map(|p| p.opener)).unwrap_or(id))
}

/// What a DevTools call came back with.
fn answer(v: &Value) -> Result<Value, String> {
    if v["ok"] == true { Ok(v["result"].clone()) } else { Err(v["result"]["message"].as_str().unwrap_or("it failed").to_string()) }
}

// A pop-up window for agents and saved logins, by the id that Valerie gave it (platform::PopupPage).

/// Its address and title, while it's open.
pub fn popup_page(id: u64) -> Option<(String, String)> {
    POPUPS.with_borrow(|p| p.values().find(|p| p.id == id).map(|p| (p.url.clone(), p.title.clone())))
}

fn ask_popup(id: u64, method: &str, params: Value, done: impl FnOnce(Result<Value, String>) + 'static) {
    let n = CALLS.with(|c| c.replace(c.get() + 1));
    let number = POPUPS.with_borrow_mut(|p| {
        let (number, p) = p.iter_mut().find(|(_, p)| p.id == id)?;
        p.waiting.insert(n, Box::new(done));
        Some(*number)
    });
    if let Some(number) = number {
        tell(number, json!({ "do": "cdp", "req": n, "method": method, "params": params }));
    }
}

/// As `WebPopup::eval`: "" for a script that threw, None when the page left first.
pub fn popup_eval(id: u64, js: &str, done: impl FnOnce(Option<String>) + 'static) {
    ask_popup(id, "Runtime.evaluate", json!({ "expression": js, "returnByValue": true, "userGesture": true }), move |r| {
        done(r.ok().map(|r| r["result"]["value"].as_str().unwrap_or_default().to_string()));
    });
}

pub fn popup_click(id: u64, x: f64, y: f64, right: bool, clicks: isize) {
    let button = if right { "right" } else { "left" };
    let mouse = |what: &str, button: &str, n: isize| ask_popup(id, "Input.dispatchMouseEvent", json!({ "type": what, "x": x, "y": y, "button": button, "clickCount": n }), |_| {});
    mouse("mouseMoved", "none", 0);
    for n in 1..=clicks {
        mouse("mousePressed", button, n);
        mouse("mouseReleased", button, n);
    }
}

pub fn popup_raise(id: u64) {
    ask_popup(id, "Page.bringToFront", json!({}), |_| {});
}

/// A pop-up's own view, to put a sheet on its window. Chromium makes those windows itself and doesn't say which is whose,
/// so with several open it's the one in front.
pub struct PopupView(Retained<AnyObject>);

impl crate::platform::PageView for PopupView {
    fn raw(&self) -> *mut AnyObject {
        Retained::as_ptr(&self.0) as *mut AnyObject
    }
}

pub fn popup_view(id: u64) -> Option<PopupView> {
    let title = popup_page(id)?.1;
    unsafe {
        let app: *mut AnyObject = msg_send![class!(NSApplication), sharedApplication];
        let all: *mut AnyObject = msg_send![app, orderedWindows]; // front to back
        let n: usize = msg_send![all, count];
        let mut found: Option<(bool, *mut AnyObject)> = None;
        for i in 0..n {
            let window: *mut AnyObject = msg_send![all, objectAtIndex: i];
            let view: *mut AnyObject = msg_send![window, contentView];
            if view.is_null() || PAGES.with_borrow(|p| p.values().any(|p| window == msg_send![p.view, window])) || !shows_chromium(view) {
                continue;
            }
            let same = text(msg_send![window, title]) == title;
            if found.is_none_or(|(s, _)| same && !s) {
                found = Some((same, view));
            }
        }
        found.and_then(|(_, v)| Retained::retain(v)).map(PopupView)
    }
}

/// Whether one of Chromium's pages is somewhere in this view.
unsafe fn shows_chromium(view: *mut AnyObject) -> bool {
    if (*view).class().name().to_bytes().starts_with(b"RenderWidgetHostView") {
        return true;
    }
    let inside: *mut AnyObject = msg_send![view, subviews];
    let n: usize = msg_send![inside, count];
    (0..n).any(|i| shows_chromium(msg_send![inside, objectAtIndex: i]))
}

pub fn popup_close(id: u64) {
    ask_popup(id, "Page.close", json!({}), |_| {});
}

/// A picture or a PDF of it.
pub fn popup_file(id: u64, method: &str, params: Value, done: impl FnOnce(Result<Vec<u8>, String>) + 'static) {
    ask_popup(id, method, params, move |r| done(r.and_then(|r| r["data"].as_str().and_then(crate::mcp::unbase64).ok_or_else(|| "nothing came back".into()))));
}

unsafe fn parse(text: *const c_char) -> Value {
    if text.is_null() { Value::Null } else { serde_json::from_slice(CStr::from_ptr(text).to_bytes()).unwrap_or_default() }
}

/// A pop-up window opened from the page or pop-up at `from`. It belongs to the page `p` either way.
fn opened(p: &Rc<Page>, popup: u64, from: &str) {
    let named = crate::platform::next_popup_id();
    let sign_in = p.on.sign_ins_come_back.then(|| Rc::new(SignIn::opened_by(from)));
    POPUPS.with_borrow_mut(|m| m.insert(popup, Popup { opener: p.id, id: named, url: String::new(), title: String::new(), sign_in, waiting: HashMap::new(), cover: None }));
    (p.on.send)(UserEvent::PopupOpened { target: p.on.target, id: named });
    for source in scripts(p.view).iter().filter_map(|(source, main_only)| late(source, *main_only)) {
        ask_frame(popup, &[], "Page.enable", json!({}));
        ask_frame(popup, &[], "Page.addScriptToEvaluateOnNewDocument", json!({ "source": source, "runImmediately": true }));
    }
    if let Some(js) = crate::streaming::source() {
        cover_popup(popup, named, &js);
    }
}

/// A pop-up that a site opened only for a file has nothing to show, unless its opener wrote something into it.
fn close_if_empty(id: u64) {
    let Some(named) = POPUPS.with_borrow(|p| p.get(&id).filter(|p| p.url.is_empty()).map(|p| p.id)) else { return };
    let js = "document.title || document.body && (document.body.firstElementChild || document.body.textContent.trim()) ? 'full' : 'empty'";
    crate::platform::later(0, move || popup_eval(named, js, move |said| {
        if said.is_some_and(|s| s.contains("empty")) {
            popup_close(named);
        }
    }));
}

extern "C" fn event(id: u64, text: *const c_char) {
    let v = unsafe { parse(text) };
    let at = |k: &str| v[k].as_str().unwrap_or_default().to_string();
    let yes = |k: &str| v[k].as_bool().unwrap_or(false);
    let what = at("on");
    if !matches!(what.as_str(), "ipc" | "cdp" | "cdp_event") {
        crate::log::verbose("chromium", format!("page {id}: {what}"));
    }
    // A download can end after its tab or pop-up closed: any page will do to tell Valerie.
    if what == "downloaded" {
        if let Some(p) = page_or_opener(id).or_else(|| PAGES.with_borrow(|p| p.values().next().cloned())) {
            (p.on.downloaded)(at("url"), Some(at("path").into()), yes("ok"));
        }
        return close_if_empty(id);
    }
    // The person chose no place for it, or it isn't allowed.
    if what == "no_download" {
        return close_if_empty(id);
    }
    if let Some((opener, named)) = POPUPS.with_borrow(|p| p.get(&id).map(|p| (p.opener, p.id))) {
        match what.as_str() {
            // It runs the same page script as its opener.
            "ipc" => {
                if let Some((p, ev)) = page(opener).zip(from_page(Target::Popup(named), yes("main"), at("url"), (id, &at("frame"), &at("origin")), at("msg"))) {
                    (p.on.send)(ev);
                }
            }
            "popup" => {
                if let Some((p, popup)) = page(opener).zip(v["popup"].as_u64()) {
                    let from = POPUPS.with_borrow(|p| p.get(&id).map(|p| p.url.clone())).unwrap_or_default();
                    opened(&p, popup, &from);
                }
            }
            "closed" => {
                // Dropped after the borrow: an answer that never comes may ask for the pop-up.
                let gone = POPUPS.with_borrow_mut(|p| p.remove(&id));
                drop(gone);
                FRAMES.with_borrow_mut(|f| f.remove(&id));
            }
            "permission" | "sign_in" | "certificate" => tell(id, json!({ "do": "answer", "id": v["id"], "yes": false })),
            "dialog" => dialog(id, std::ptr::null_mut(), &v),
            "open_tab" => {
                if let Some(p) = page(opener) {
                    (p.on.send)(UserEvent::NewWindow { target: p.on.target, url: at("url") });
                }
            }
            "copy" => copy_text(&at("text")),
            "cdp_event" => cover_frames_soon(id, v.clone()),
            "cdp" => {
                let reply = v["req"].as_i64().and_then(|n| POPUPS.with_borrow_mut(|p| p.get_mut(&id)?.waiting.remove(&n)));
                if let Some(done) = reply {
                    done(answer(&v));
                }
            }
            "answer" | "frames" => {
                let (n, said) = answered(&v);
                let reply = POPUPS.with_borrow_mut(|p| p.get_mut(&id)?.waiting.remove(&n));
                if let Some(done) = reply {
                    done(Ok(said));
                }
            }
            "address" | "start" | "end" => POPUPS.with_borrow_mut(|p| p.get_mut(&id).into_iter().for_each(|p| p.url = at("url"))),
            "title" => POPUPS.with_borrow_mut(|p| p.get_mut(&id).into_iter().for_each(|p| p.title = at("title"))),
            _ => {}
        }
        return;
    }
    let Some(p) = page(id) else { return };
    let delegate: *mut AnyObject = unsafe { msg_send![p.view, navigationDelegate] };
    let nothing = nothing();
    if p.blank_first.get() && matches!(what.as_str(), "start" | "end" | "address" | "title") {
        if what == "end" {
            if let Some(cookies) = p.first_cookies.take() {
                let load = json!({ "do": "load", "url": p.url.borrow().clone(), "headers": p.first_headers.take() });
                let page = p.clone();
                let site = move || {
                    put_cookies(&page.clone(), cookies, move |n| {
                        if n > 0 {
                            crate::log::line("chromium", format!("brought {n} cookies along from WebKit"));
                        }
                        bring_storage(&page, &page.url.borrow().clone());
                        match crate::streaming::source() {
                            Some(js) => cover(&page, &js, move || tell(id, load)),
                            None => tell(id, load),
                        }
                    })
                };
                bring_logins(&p, Box::new(site));
            }
        }
        if what != "start" || at("url") == "about:blank" {
            return;
        }
        p.blank_first.set(false);
        say(&p, "Page.resetNavigationHistory", json!({}));
    }
    if what == "start" && std::mem::take(&mut p.been.borrow_mut().going) {
        say(&p, "Page.resetNavigationHistory", json!({}));
    }
    if what == "start" {
        p.frame_processes.borrow_mut().clear();
    }
    match what.as_str() {
        "ipc" => {
            if let Some(ev) = from_page(p.on.target, yes("main"), at("url"), (id, &at("frame"), &at("origin")), at("msg")) {
                (p.on.send)(ev);
            }
        }
        "state" => {
            p.loading.set(yes("loading"));
            p.back.set(yes("back"));
            p.forward.set(yes("forward"));
        }
        // wry's own delegate hears about each page, so what Valerie hooked up there runs for these too.
        "start" => {
            p.url.replace(at("url"));
            p.awaits.take();
            p.scroll.take();
            // Chromium keeps a zoom for each site and Valerie one for each tab: Valerie's wins.
            tell(id, json!({ "do": "zoom", "factor": p.zoom.get() }));
            if !delegate.is_null() {
                let _: () = unsafe { msg_send![delegate, webView: p.view, didCommitNavigation: &*nothing] };
            }
            learn_history(&p);
        }
        "end" => {
            p.url.replace(at("url"));
            p.signed_in.take();
            storage_is_here(&p, &at("url"));
            if !delegate.is_null() {
                let _: () = unsafe { msg_send![delegate, webView: p.view, didFinishNavigation: &*nothing] };
            }
            report_blocked(&p, delegate);
            if let Some((_, html)) = p.failed.take().filter(|(url, _)| *url == at("url")) {
                show_error(&p, &html);
            }
            add_filters(&p, &at("url"), true, true);
            learn_history(&p);
            let scroll = p.been.borrow_mut().scroll.take();
            if let Some((x, y)) = scroll {
                say(&p, "Runtime.evaluate", json!({ "expression": format!("window.__valerie && __valerie.scrollBack && __valerie.scrollBack({x}, {y})") }));
            }
        }
        "address" => {
            p.url.replace(at("url"));
            learn_history(&p);
        }
        // -3: stopped on purpose (a download, another page asked for).
        "error" if v["code"] == -3 => {}
        "error" => {
            crate::log::line("page", format!("{} didn't load in Chromium ({}): {}", crate::filters::host_of(&at("url")), v["code"], at("text")));
            // No "start" comes for these, and a tab whose first page failed would never run a script.
            p.url.replace(at("url"));
            if !delegate.is_null() {
                let _: () = unsafe { msg_send![delegate, webView: p.view, didCommitNavigation: &*nothing] };
            }
            if let Some(html) = v["code"].as_i64().and_then(|code| error_page(&at("url"), code, &at("text"))) {
                p.failed.replace(Some((at("url"), html)));
            }
        }
        "title" => unsafe {
            let key = NSString::from_str("title");
            let _: () = msg_send![p.view, willChangeValueForKey: &*key];
            p.title.replace(at("title"));
            let _: () = msg_send![p.view, didChangeValueForKey: &*key];
        },
        "cdp" => {
            let reply = v["req"].as_i64().and_then(|n| p.waiting.borrow_mut().remove(&n));
            if let Some(done) = reply {
                done(answer(&v));
            }
        }
        "answer" | "frames" => {
            let (n, said) = answered(&v);
            let reply = p.waiting.borrow_mut().remove(&n);
            if let Some(done) = reply {
                done(Ok(said));
            }
        }
        "popup" => {
            if let Some(popup) = v["popup"].as_u64() {
                let from = p.url.borrow().clone();
                opened(&p, popup, &from);
            }
        }
        "open_tab" => {
            if let Some(url) = crate::chromium_extensions::page(&at("url")) {
                (p.on.send)(UserEvent::NewWindow { target: p.on.target, url });
            }
        }
        "process" => {
            let pid = at("msg").parse().unwrap_or(0);
            let mut frames = p.frame_processes.borrow_mut();
            if yes("main") {
                p.process.set(pid);
            } else {
                if !frames.contains(&pid) {
                    frames.push(pid);
                }
                clean_frame(&p, &at("frame"), &at("origin"), &at("url"));
            }
        }
        "devtools" => p.devtools.set(yes("open")),
        "copy" => copy_text(&at("text")),
        "copy_element" => crate::ext_more::page_item_clicked(p.view),
        "view_source" => (p.on.send)(UserEvent::Chromium(crate::app::chromium_ui::Event::Source(p.on.target))),
        "fullscreen" => fill_window(&p, yes("full")),
        "media" => {
            p.camera.set(yes("camera"));
            p.microphone.set(yes("microphone"));
        }
        "permission" => permission(&p, &v),
        "dialog" => dialog(id, p.view, &v),
        "sign_in" => sign_in(&p, &v, delegate),
        "certificate" => {
            let question = v["id"].clone();
            let answer = move |n: Option<usize>| tell(id, json!({ "do": "answer", "id": question, "yes": n.is_some(), "pick": n }));
            if !crate::platform::CLIENT_CERTIFICATES.load(std::sync::atomic::Ordering::Relaxed) {
                return answer(None);
            }
            let names: Vec<String> = v["names"].as_array().into_iter().flatten().map(|n| n.as_str().unwrap_or("Certificate").to_string()).collect();
            unsafe { crate::client_certs::choose(p.view, &at("host"), names, answer) }
        }
        "stuck" => {
            if !delegate.is_null() {
                let _: () = unsafe { msg_send![delegate, _webViewWebProcessDidBecomeUnresponsive: p.view] };
            }
        }
        "crashed" => {
            p.process.set(0);
            p.frame_processes.borrow_mut().clear();
            crate::log::line("chromium", format!("a page's process ended ({})", at("text")));
            if !delegate.is_null() {
                let _: () = unsafe { msg_send![delegate, webViewWebContentProcessDidTerminate: p.view] };
            }
        }
        // Chromium takes a new page for visible and only hears of changes, so one made in the background is hidden again.
        "created" => unsafe {
            if msg_send![p.view, isHidden] {
                let _: () = msg_send![p.view, setHidden: false];
                let _: () = msg_send![p.view, setHidden: true];
            }
        },
        "cdp_event" => cover_frames_soon(id, v.clone()),
        "failed" => crate::log::line("chromium", "a page couldn't be made"),
        "script-error" => crate::log::verbose("chromium", format!("a page script failed: {}", at("msg"))),
        _ => {}
    }
}

fn copy_text(text: &str) {
    if let Err(e) = arboard::Clipboard::new().and_then(|mut c| c.set_text(text)) {
        crate::log::line("chromium", format!("couldn't copy: {e}"));
    }
}

extern "C" fn decide(id: u64, text: *const c_char) -> *const c_char {
    thread_local!(static ANSWER: RefCell<CString> = RefCell::new(CString::default()));
    let v = unsafe { parse(text) };
    let Some(p) = page_or_opener(id) else { return std::ptr::null() };
    let url = v["url"].as_str().unwrap_or_default().to_string();
    let answer = match v["ask"].as_str().unwrap_or_default() {
        "navigate" => {
            let main = v["main"] == true;
            wry::set_page_navigating(id == p.id && main);
            let popup = POPUPS.with_borrow(|m| m.get(&id).filter(|_| main).map(|w| (w.id, w.sign_in.clone())));
            let back = popup.is_some_and(|(named, s)| s.is_some_and(|s| !s.may_go(Target::Popup(named), &url, |ev| (p.on.send)(ev))));
            let go = !back && (p.on.navigate)(url.clone());
            if go && id == p.id {
                if main {
                    bring_storage(&p, &url);
                }
                add_filters(&p, &url, v["main"] == true, false);
            }
            (!go).then(|| "no".to_string())
        }
        "popup" => {
            let size = v["size"][0].as_f64().zip(v["size"][1].as_f64());
            (p.on.popup)(&url, size, v["gesture"] == true).map(|_| "window".to_string())
        }
        "download" => {
            let mut path = std::path::PathBuf::from(v["name"].as_str().unwrap_or_default());
            (p.on.download)(url, &mut path).then(|| path.to_string_lossy().into_owned())
        }
        "menu" => crate::ext_more::page_item_label(&p.url.borrow()).filter(|_| id == p.id),
        _ => None,
    };
    let Some(text) = answer.and_then(|a| CString::new(a).ok()) else { return std::ptr::null() };
    ANSWER.with(|a| {
        a.replace(text);
        a.borrow().as_ptr()
    })
}

/// What was blocked since a page last heard of it, by view. Chromium asks on a thread of its own.
static BLOCKED: Mutex<Vec<(u64, String)>> = Mutex::new(Vec::new());

/// CEF's names for what a request is for.
fn kind(resource: c_int) -> crate::filters::Kind {
    use crate::filters::Kind;
    match resource {
        0 | 19 => Kind::Document,
        1 | 20 => Kind::Frame,
        2 => Kind::Style,
        3 | 9 | 10 | 15 => Kind::Script,
        4 | 12 => Kind::Image,
        5 => Kind::Font,
        7 | 17 => Kind::Object,
        8 => Kind::Media,
        13 => Kind::Xhr,
        14 => Kind::Ping,
        _ => Kind::Other,
    }
}

extern "C" fn block(id: u64, url: *const c_char, page: *const c_char, resource: c_int) -> c_int {
    if url.is_null() || page.is_null() {
        return 0;
    }
    let (url, page) = unsafe { (CStr::from_ptr(url).to_string_lossy(), CStr::from_ptr(page).to_string_lossy()) };
    let asked = crate::filters::Request { url: &url, page: &page, from: &page, kind: kind(resource) };
    if crate::blocking::decide(&asked) == crate::filters::Decision::Allow {
        return 0;
    }
    if let Ok(mut b) = BLOCKED.lock() {
        if b.len() < 2000 {
            b.push((id, url.into_owned()));
        }
    }
    1
}

/// Counts what was blocked where WebKit's own reports are counted (`blocking::mac::blocked_on`).
fn report_blocked(p: &Page, delegate: *mut AnyObject) {
    let mine: Vec<String> = BLOCKED.lock().map(|mut b| b.extract_if(.., |(id, _)| *id == p.id).map(|(_, u)| u).collect()).unwrap_or_default();
    if delegate.is_null() || mine.is_empty() {
        return;
    }
    let (action, name) = (new(class_with(c"ValerieChromiumBlocked", class!(NSObject), |c| unsafe {
        c.add_method(sel!(blockedLoad), yes as extern "C-unwind" fn(_, _) -> _);
    })), NSString::from_str("chromium"));
    for u in mine {
        unsafe {
            let url: *mut AnyObject = msg_send![class!(NSURL), URLWithString: &*NSString::from_str(&u)];
            if !url.is_null() {
                let _: () = msg_send![delegate, _webView: p.view, contentRuleListWithIdentifier: &*name, performedAction: &*action, forURL: url];
            }
        }
    }
}

/// The scripts that hide ads, for a frame that has a process of its own and just started in it (a YouTube player in an
/// article). `url` can still be the address before.
fn clean_frame(p: &Page, frame: &str, origin: &str, url: &str) {
    if frame.is_empty() || !FILTERS_READ.load(Relaxed) || !crate::blocking::on_for(&p.url.borrow()) {
        return;
    }
    let there = crate::passwords::origin_of(url).is_some_and(|o| o == origin);
    let root = format!("{origin}/");
    if let Some(js) = crate::blocking::page_script(if there { url } else { &root }, true) {
        tell(p.id, json!({ "do": "ask", "frame": frame, "js": js }));
    }
}

/// The scripts that hide ads on a site, in place before its page starts. `clean_frame` is for frames of other sites.
fn add_filters(p: &Rc<Page>, url: &str, main: bool, late: bool) {
    if main && !late {
        for id in p.filters.take().into_values().flatten() {
            say(p, "Page.removeScriptToEvaluateOnNewDocument", json!({ "identifier": id }));
        }
    }
    let host = crate::filters::host_of(url).to_ascii_lowercase();
    let page = if main { url.to_string() } else { p.url.borrow().clone() };
    if host.is_empty() || *p.first_host.borrow() == host || !FILTERS_READ.load(Relaxed) || !crate::blocking::on_for(&page) || p.filters.borrow().contains_key(&host) {
        return;
    }
    p.filters.borrow_mut().insert(host.clone(), None);
    let Some(source) = crate::blocking::page_script(url, true) else { return };
    // The page is here already (it came before the filters were read): better late than not.
    if late {
        tell(p.id, json!({ "do": "run", "js": source }));
    }
    let page = p.clone();
    call(p, "Page.addScriptToEvaluateOnNewDocument", json!({ "source": source }), move |r| {
        if let (Ok(r), Some(slot)) = (r, page.filters.borrow_mut().get_mut(&host)) {
            *slot = r["identifier"].as_str().map(str::to_string);
        }
    });
}

fn learn_history(p: &Rc<Page>) {
    let page = p.clone();
    call(p, "Page.getNavigationHistory", json!({}), move |r| {
        let Ok(r) = r else { return };
        let text = |v: &Value| v.as_str().unwrap_or_default().to_string();
        let entries: Vec<_> = r["entries"].as_array().into_iter().flatten().map(|e| (e["id"].as_i64().unwrap_or(-1), text(&e["title"]), text(&e["url"]))).collect();
        // Going somewhere new leaves what was ahead behind.
        if entries.len() > 1 && !page.been.borrow().going {
            page.been.borrow_mut().after.clear();
        }
        page.history.replace((entries, r["currentIndex"].as_u64().unwrap_or(0) as usize));
    });
}

/// Every page that the tab can go to, in order, and which one shows. A number is Chromium's own for it.
type Places = (Vec<(Option<i64>, String, String)>, usize);

fn places(p: &Page) -> Places {
    let (own, been) = (p.history.borrow(), p.been.borrow());
    let kept = |list: &[(String, String)]| list.iter().map(|(title, url)| (None, title.clone(), url.clone())).collect::<Vec<_>>();
    let mut all = kept(&been.before);
    let now = if been.going || own.0.is_empty() {
        all.push((None, p.title.borrow().clone(), p.url.borrow().clone()));
        been.before.len()
    } else {
        all.extend(own.0.iter().map(|(id, title, url)| (Some(*id), title.clone(), url.clone())));
        been.before.len() + own.1
    };
    all.extend(kept(&been.after));
    (all, now)
}

/// Some pages back (negative) or forward.
fn go(p: &Rc<Page>, steps: isize) {
    let (all, now) = places(p);
    let Some(to) = now.checked_add_signed(steps).filter(|to| *to < all.len()) else { return };
    if let Some(id) = all[to].0 {
        return say(p, "Page.navigateToHistoryEntry", json!({ "entryId": id }));
    }
    let rest = |list: &[(Option<i64>, String, String)]| list.iter().map(|(_, title, url)| (title.clone(), url.clone())).collect();
    p.been.replace(Been { before: rest(&all[..to]), after: rest(&all[to + 1..]), going: true, scroll: None });
    load_url(p, &all[to].2, vec![]);
}

/// Where the tab has been, for `page_history.rs`. None: nowhere yet.
pub fn kept_history(wv: &wry::WebView) -> Option<Vec<u8>> {
    use wry::WebViewExtMacOS;
    let p = of(Retained::as_ptr(&wv.webview()) as *mut AnyObject)?;
    let (all, now) = places(&p);
    let pages: Vec<Value> = all.iter().map(|(_, title, url)| json!([title, url])).collect();
    // A page whose address is a picture or a document of its own isn't worth keeping.
    if all.iter().any(|(_, _, url)| url.len() > 100_000) {
        return None;
    }
    Some([KEPT, json!({ "pages": pages, "now": now, "scroll": p.scroll.get() }).to_string().as_bytes()].concat())
}

/// The same from a page in WebKit whose tab goes on here, at `url`.
pub fn history_from(wv: &wry::WebView, url: &str) -> Vec<u8> {
    let [mut before, after] = crate::platform::pages_around(wv);
    // On the way to a site that opens here, the page it was on is one to go back to.
    let from = wv.url().unwrap_or_default();
    let after = if from != url && from.starts_with("http") {
        before.insert(0, (String::new(), from));
        vec![]
    } else {
        after
    };
    let now = before.len();
    let pages: Vec<_> = before.into_iter().rev().chain([(String::new(), url.to_string())]).chain(after).collect();
    [KEPT, json!({ "pages": pages, "now": now }).to_string().as_bytes()].concat()
}

/// In front of what `kept_history` writes, so WebKit's own kind is told apart.
pub const KEPT: &[u8] = b"chromium\n";

/// A tab is back: its address loads as ever, and this is what was around it.
pub fn bring_back(wv: &wry::WebView, kept: &[u8]) {
    use wry::WebViewExtMacOS;
    let Some(p) = of(Retained::as_ptr(&wv.webview()) as *mut AnyObject) else { return };
    if let Some(been) = read_kept(kept) {
        p.been.replace(been);
    }
}

fn read_kept(kept: &[u8]) -> Option<Been> {
    let v: Value = serde_json::from_slice(kept.strip_prefix(KEPT)?).ok()?;
    let mut before: Vec<(String, String)> = serde_json::from_value(v["pages"].clone()).ok()?;
    let now = v["now"].as_u64()? as usize;
    if now >= before.len() {
        return None;
    }
    let after = before.split_off(now + 1);
    before.pop();
    Some(Been { before, after, going: false, scroll: serde_json::from_value(v["scroll"].clone()).ok() })
}

/// The page stopped scrolling here (content.js).
pub fn scrolled(wv: &wry::WebView, x: f64, y: f64) {
    use wry::WebViewExtMacOS;
    if let Some(p) = of(Retained::as_ptr(&wv.webview()) as *mut AnyObject) {
        p.scroll.set((x, y));
    }
}

// ---------------------------------------------------------------- questions to the person

fn permission(p: &Rc<Page>, v: &Value) {
    let kinds: Vec<&str> = v["kinds"].as_array().into_iter().flatten().filter_map(Value::as_str).collect();
    let (id, question) = (p.id, v["id"].clone());
    let answer = move |yes: bool| tell(id, json!({ "do": "answer", "id": question, "yes": yes }));
    let choices: Vec<wry::PermissionResponse> = kinds
        .iter()
        .map(|k| match *k {
            "camera" => (p.on.permission)(wry::PermissionKind::Camera),
            "microphone" => (p.on.permission)(wry::PermissionKind::Microphone),
            _ => wry::PermissionResponse::Default,
        })
        .collect();
    if choices.iter().any(|c| matches!(c, wry::PermissionResponse::Deny)) {
        return answer(false);
    }
    if !choices.is_empty() && choices.iter().all(|c| matches!(c, wry::PermissionResponse::Allow)) {
        return answer(true);
    }
    let names: Vec<&str> = kinds.iter().map(|k| match *k { "camera" => "your camera", "microphone" => "your microphone", "screen" => "a picture of your screen", "location" => "your location", other => other }).collect();
    if names.is_empty() {
        return answer(false);
    }
    let host = crate::filters::host_of(v["origin"].as_str().unwrap_or_default()).trim_start_matches("www.").to_string();
    crate::platform::page_sheet(p.view, &format!("Allow {host} to use {}?", names.join(" and ")), "", &["Allow", "Don't Allow"], None, move |button, _| answer(button == 0));
}

const LEAVE: (&str, &str, &[&str]) = ("Leave this page?", "What you changed on it may not be saved.", &["Leave", "Stay"]);

/// Whether the page has work that isn't saved, as it would tell Chromium when it's left. Only a page that you've touched
/// gets to say so.
const UNSAVED: &str = "(() => { if (window.__valerie && __valerie.touched && !__valerie.touched()) return false; \
    const e = document.createEvent('BeforeUnloadEvent'); e.initEvent('beforeunload', false, true); dispatchEvent(e); \
    return e.defaultPrevented || !!e.returnValue; })()";

/// As `platform::may_close`: false while the page is being asked. One that hangs closes after a second.
pub fn may_close(wv: &wry::WebView, then: impl FnOnce(bool) + 'static) -> bool {
    use wry::WebViewExtMacOS;
    let Some(p) = of(Retained::as_ptr(&wv.webview()) as *mut AnyObject) else { return true };
    if p.closing.replace(true) {
        return true;
    }
    let then = Rc::new(Cell::new(Some(then)));
    let (late, page) = (then.clone(), p.clone());
    call(&p, "Runtime.evaluate", json!({ "expression": UNSAVED, "returnByValue": true }), move |r| {
        let Some(then) = then.take() else { return };
        if !r.is_ok_and(|r| r["result"]["value"] == true) {
            return then(true);
        }
        if crate::platform::out_of_view(page.view) {
            page.closing.set(false);
            return then(false);
        }
        crate::platform::page_sheet(page.view, LEAVE.0, LEAVE.1, LEAVE.2, None, move |button, _| {
            if button == 0 {
                then(true);
            } else {
                page.closing.set(false);
            }
        });
    });
    crate::platform::later(1000, move || {
        if let Some(then) = late.take() {
            then(true);
        }
    });
    false
}

fn dialog(id: u64, view: *mut AnyObject, v: &Value) {
    let host = crate::filters::host_of(v["origin"].as_str().unwrap_or_default()).trim_start_matches("www.").to_string();
    let title = if host.is_empty() { "This page says".to_string() } else { format!("{host} says") };
    let text = v["text"].as_str().unwrap_or_default();
    let question = v["id"].clone();
    let answer = move |button: usize, typed: Option<String>| tell(id, json!({ "do": "answer", "id": question, "yes": button == 0, "text": typed.unwrap_or_default() }));
    match v["kind"].as_str().unwrap_or_default() {
        "leave" if crate::platform::leaves_at_once(view) => answer(0, None),
        "alert" => crate::platform::page_says(view, &title, text, &["OK"], None, answer),
        "prompt" => crate::platform::page_says(view, &title, text, &["OK", "Cancel"], Some(v["default"].as_str().unwrap_or_default()), answer),
        "leave" => crate::platform::page_sheet(view, LEAVE.0, LEAVE.1, LEAVE.2, None, answer),
        _ => crate::platform::page_says(view, &title, text, &["OK", "Cancel"], None, answer),
    }
}

/// A site that asks for a name and password over HTTP. The delegate that answers WebKit's pages answers here too, so
/// password extensions and Valerie's own box work the same.
fn sign_in(p: &Rc<Page>, v: &Value, delegate: *mut AnyObject) {
    let text_of = |k: &str| NSString::from_str(v[k].as_str().unwrap_or_default());
    let host = v["host"].as_str().unwrap_or_default().to_string();
    let (id, question, page) = (p.id, v["id"].clone(), p.clone());
    let before = isize::from(!host.is_empty() && *p.signed_in.borrow() == host);
    crate::log::verbose("chromium", format!("{host} asked for a name and password"));
    let answer = RcBlock::new(move |_choice: isize, credential: *mut AnyObject| {
        let (name, password) = unsafe { if credential.is_null() { Default::default() } else { (text(msg_send![credential, user]), text(msg_send![credential, password])) } };
        page.signed_in.replace(if credential.is_null() { String::new() } else { host.clone() });
        tell(id, json!({ "do": "answer", "id": question, "yes": !credential.is_null(), "name": name, "text": password }));
    });
    let secure = p.url.borrow().starts_with("https://");
    let (protocol, method) = (NSString::from_str(if secure { "https" } else { "http" }), NSString::from_str(if v["scheme"].as_str().is_some_and(|s| s.eq_ignore_ascii_case("digest")) { "NSURLAuthenticationMethodHTTPDigest" } else { "NSURLAuthenticationMethodHTTPBasic" }));
    let null = std::ptr::null_mut::<AnyObject>();
    unsafe {
        let space: *mut AnyObject = msg_send![class!(NSURLProtectionSpace), alloc];
        let space: *mut AnyObject = msg_send![space, initWithHost: &*text_of("host"), port: v["port"].as_i64().unwrap_or(0) as isize, protocol: &*protocol, realm: &*text_of("realm"), authenticationMethod: &*method];
        let url: *mut AnyObject = msg_send![p.view, URL];
        let kind = NSString::from_str("text/html");
        let response: *mut AnyObject = msg_send![class!(NSURLResponse), alloc];
        let response: *mut AnyObject = msg_send![response, initWithURL: url, MIMEType: &*kind, expectedContentLength: 0isize, textEncodingName: null];
        let challenge: *mut AnyObject = msg_send![class!(NSURLAuthenticationChallenge), alloc];
        let challenge: *mut AnyObject = msg_send![challenge, initWithProtectionSpace: space, proposedCredential: null, previousFailureCount: before, failureResponse: response, error: null, sender: &*nothing()];
        let can: bool = !delegate.is_null() && msg_send![delegate, respondsToSelector: sel!(webView:didReceiveAuthenticationChallenge:completionHandler:)];
        if can {
            let _: () = msg_send![delegate, webView: p.view, didReceiveAuthenticationChallenge: challenge, completionHandler: &*answer];
        } else {
            answer.call((1, null));
        }
        for o in [space, response, challenge] {
            let _: () = msg_send![o, release];
        }
    }
}

// ---------------------------------------------------------------- full screen

/// Something on the page (a video) asked to fill the screen: its view fills the window, and the window goes full screen.
fn fill_window(p: &Rc<Page>, on: bool) {
    const FULL_SCREEN: usize = 1 << 14;
    unsafe {
        let window: *mut AnyObject = msg_send![p.view, window];
        let parent: *mut AnyObject = msg_send![p.view, superview];
        if window.is_null() || parent.is_null() || on == p.full.borrow().is_some() {
            return;
        }
        let style: usize = msg_send![window, styleMask];
        let is_full = style & FULL_SCREEN != 0;
        if on {
            let frame: NSRect = msg_send![p.view, frame];
            p.full.replace(Some((frame, !is_full)));
            let layer: *mut AnyObject = msg_send![p.view, layer];
            if !layer.is_null() {
                let _: () = msg_send![layer, setCornerRadius: 0.0f64];
            }
            let all: NSRect = msg_send![parent, bounds];
            let _: () = msg_send![p.view, setAutoresizingMask: 18usize]; // as wide and high as the window
            let _: () = msg_send![parent, addSubview: p.view, positioned: 1isize, relativeTo: std::ptr::null_mut::<AnyObject>()];
            let _: () = msg_send![p.view, setFrame: all];
            if !is_full {
                let _: () = msg_send![window, toggleFullScreen: std::ptr::null_mut::<AnyObject>()];
            }
        } else if let Some((frame, went)) = p.full.take() {
            let _: () = msg_send![p.view, setFrame: frame];
            if went && is_full {
                let _: () = msg_send![window, toggleFullScreen: std::ptr::null_mut::<AnyObject>()];
            }
            (p.on.send)(UserEvent::PageFullscreen { view: 0, on: false });
        }
    }
}

// ---------------------------------------------------------------- the view

/// The class for a page's view; `handlers` are for the view that's made next.
pub fn next_view(handlers: Handlers) -> &'static AnyClass {
    NEXT.set(Some(handlers));
    class_with(c"ValerieChromiumView", wry::WryWebView::class(), |c| unsafe {
        c.add_method(sel!(_close), close as extern "C-unwind" fn(_, _));
        c.add_method(sel!(loadRequest:), load_request as extern "C-unwind" fn(_, _, _) -> _);
        c.add_method(sel!(loadHTMLString:baseURL:), load_html as extern "C-unwind" fn(_, _, _, _) -> _);
        c.add_method(sel!(reload), reload as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(reloadFromOrigin), hard_reload as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(stopLoading), stop_loading as extern "C-unwind" fn(_, _));
        c.add_method(sel!(magnification), magnification as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(setMagnification:), unpinch as extern "C-unwind" fn(_, _, _));
        c.add_method(sel!(goBack), go_back as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(goForward), go_forward as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(canGoBack), can_go_back as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(canGoForward), can_go_forward as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(isLoading), is_loading as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(URL), address as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(title), title as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(pageZoom), zoom as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(setPageZoom:), set_zoom as extern "C-unwind" fn(_, _, _));
        c.add_method(sel!(setAppearance:), set_appearance as extern "C-unwind" fn(_, _, _));
        c.add_method(sel!(evaluateJavaScript:completionHandler:), evaluate as extern "C-unwind" fn(_, _, _, _));
        c.add_method(sel!(takeSnapshotWithConfiguration:completionHandler:), snapshot as extern "C-unwind" fn(_, _, _, _));
        c.add_method(sel!(createPDFWithConfiguration:completionHandler:), pdf as extern "C-unwind" fn(_, _, _, _));
        c.add_method(sel!(printOperationWithPrintInfo:), print as extern "C-unwind" fn(_, _, _) -> _);
        c.add_method(sel!(backForwardList), history as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(goToBackForwardListItem:), go_to as extern "C-unwind" fn(_, _, _) -> _);
        c.add_method(sel!(cameraCaptureState), camera as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(microphoneCaptureState), microphone as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(_setPageMuted:), set_muted as extern "C-unwind" fn(_, _, _));
        c.add_method(sel!(fullscreenState), fullscreen_state as extern "C-unwind" fn(_, _) -> _);
        // wry's DevTools calls go through "_inspector".
        c.add_method(sel!(_inspector), inspector as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(show), show_devtools as extern "C-unwind" fn(_, _));
        c.add_method(sel!(close), close_devtools as extern "C-unwind" fn(_, _));
        c.add_method(sel!(isVisible), devtools_open as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(becomeFirstResponder), take_focus as extern "C-unwind" fn(_, _) -> _);
        for key in [sel!(keyDown:), sel!(keyUp:)] {
            c.add_method(key, key_event as extern "C-unwind" fn(_, _, _));
        }
        // Chromium's view is on top and gets these first; WebKit's empty page has nothing to do with what it passes on.
        for mouse in [
            sel!(mouseDown:), sel!(mouseUp:), sel!(mouseMoved:), sel!(mouseDragged:), sel!(mouseEntered:), sel!(mouseExited:), sel!(rightMouseDown:), sel!(rightMouseUp:),
            sel!(rightMouseDragged:), sel!(otherMouseDown:), sel!(otherMouseUp:), sel!(otherMouseDragged:), sel!(scrollWheel:), sel!(magnifyWithEvent:), sel!(swipeWithEvent:), sel!(cursorUpdate:),
        ] {
            c.add_method(mouse, ignore as extern "C-unwind" fn(_, _, _));
        }
    })
}

/// Makes an Objective-C class once.
fn class_with(name: &'static CStr, parent: &AnyClass, add: impl FnOnce(&mut ClassBuilder)) -> &'static AnyClass {
    AnyClass::get(name).unwrap_or_else(|| {
        let mut c = ClassBuilder::new(name, parent).expect("the name is free");
        add(&mut c);
        c.register()
    })
}

fn new(class: &AnyClass) -> Retained<AnyObject> {
    unsafe { msg_send![class, new] }
}

fn nothing() -> Retained<AnyObject> {
    new(class!(NSObject))
}

fn of(view: *mut AnyObject) -> Option<Rc<Page>> {
    PAGES.with_borrow(|p| p.values().find(|p| p.view == view).cloned())
}

/// Players in the pages that load here wait, as long as nobody has looked at the tab (platform.rs, `hush`).
pub fn hold_players(view: *mut AnyObject, on: bool) {
    thread_local!(static HOLDS: RefCell<HashMap<u64, Option<String>>> = RefCell::default());
    let Some(p) = of(view) else { return };
    let id = p.id;
    if !on {
        if let Some(Some(script)) = HOLDS.with_borrow_mut(|h| h.remove(&id)) {
            say(&p, "Page.removeScriptToEvaluateOnNewDocument", json!({ "identifier": script }));
        }
        return;
    }
    HOLDS.with_borrow_mut(|h| h.insert(id, None));
    call(&p.clone(), "Page.addScriptToEvaluateOnNewDocument", json!({ "source": crate::platform::HOLD_PLAYERS }), move |r| {
        let Some(script) = r.ok().and_then(|r| r["identifier"].as_str().map(str::to_string)) else { return };
        // Somebody looked at it before the answer came.
        if !HOLDS.with_borrow_mut(|h| h.get_mut(&id).map(|s| s.replace(script.clone())).is_some()) {
            say(&p, "Page.removeScriptToEvaluateOnNewDocument", json!({ "identifier": script }));
        }
    });
}

pub fn is_page(view: *mut AnyObject) -> bool {
    running() && of(view).is_some()
}

/// Whether Chromium shows this view's page.
pub fn shows(wv: &wry::WebView) -> bool {
    use wry::WebViewExtMacOS;
    running() && of(Retained::as_ptr(&wv.webview()) as *mut AnyObject).is_some()
}

/// Presses an extension's button for a page, with its popup below a point in one of Valerie's views. False when this
/// page can't have it: WebKit shows it, it's private, or the extension doesn't run in Chromium.
pub fn press_extension(wv: &wry::WebView, name: &str, beside: *mut AnyObject, x: f64, y: f64) -> bool {
    use wry::WebViewExtMacOS;
    let page = running().then(|| of(Retained::as_ptr(&wv.webview()) as *mut AnyObject)).flatten().filter(|p| !p.on.profile.is_empty());
    let Some((p, id)) = page.zip(crate::chromium_extensions::id(name)) else { return false };
    unsafe {
        let window: *mut AnyObject = msg_send![beside, window];
        if window.is_null() {
            return false;
        }
        let at: NSPoint = msg_send![beside, convertPoint: NSPoint::new(x, y), toView: std::ptr::null::<AnyObject>()];
        let at: NSPoint = msg_send![window, convertPointToScreen: at];
        tell(p.id, json!({ "do": "extension", "extension": id, "x": at.x, "y": at.y }));
    }
    true
}

/// Where a mouse event at a spot in the window, or a key (None), goes: Chromium's own view inside the page's, or the page's view
/// when WebKit shows it. The pages before it are in there too, hidden, for going back.
pub fn event_view(view: *mut AnyObject, at: Option<NSPoint>) -> *mut AnyObject {
    unsafe fn front(view: *mut AnyObject, at: Option<NSPoint>) -> Option<*mut AnyObject> {
        let inside: *mut AnyObject = msg_send![view, subviews];
        let n: usize = msg_send![inside, count];
        (0..n).rev().find_map(|i| {
            let v: *mut AnyObject = msg_send![inside, objectAtIndex: i];
            let hidden: bool = msg_send![v, isHidden];
            if hidden {
                return None;
            }
            if !(*v).class().name().to_bytes().starts_with(b"RenderWidgetHostView") {
                return front(v, at);
            }
            let here = at.is_none_or(|at| {
                let bounds: NSRect = msg_send![v, bounds];
                let p: NSPoint = msg_send![v, convertPoint: at, fromView: std::ptr::null_mut::<AnyObject>()];
                p.x >= 0.0 && p.y >= 0.0 && p.x <= bounds.size.width && p.y <= bounds.size.height
            });
            here.then_some(v)
        })
    }
    if !running() || of(view).is_none() {
        return view;
    }
    unsafe { front(view, at) }.unwrap_or(view)
}

/// Clicks (or only points, 0 clicks) in a page that shares its place with developer tools, wherever they put it and at whatever
/// scale they show it. False: the page fills its place, so mouse events work as they are. `x` and `y` are points within the page.
pub fn click_beside_devtools(view: *mut AnyObject, x: f64, y: f64, right: bool, clicks: isize) -> bool {
    let Some(p) = of(view).filter(|_| running()) else { return false };
    let page = event_view(view, None);
    if page == view {
        return false;
    }
    let (whole, part): (NSRect, NSRect) = unsafe { (msg_send![view, bounds], msg_send![page, bounds]) };
    if (whole.size.width - part.size.width).abs() < 1.0 && (whole.size.height - part.size.height).abs() < 1.0 {
        return false;
    }
    let button = if right { "right" } else { "left" };
    let mouse = |what: &str, button: &str, n: isize| call(&p, "Input.dispatchMouseEvent", json!({ "type": what, "x": x, "y": y, "button": button, "clickCount": n }), |_| {});
    mouse("mouseMoved", "none", 0);
    for n in 1..=clicks {
        mouse("mousePressed", button, n);
        mouse("mouseReleased", button, n);
    }
    true
}

fn text(s: *mut AnyObject) -> String {
    if s.is_null() { String::new() } else { unsafe { (*(s as *mut NSString)).to_string() } }
}

type This = *mut AnyObject;

/// Valerie's page for an address that didn't load (`pages.error_page`), as WebKit tabs have it. None leaves Chromium's own:
/// for certificates it has the way past them.
fn error_page(url: &str, code: i64, why: &str) -> Option<String> {
    use crate::platform::{error_page_html, ERROR_PAGE, OFFLINE_GAME};
    // Chromium's number, and the system's for the same thing.
    let code = match code {
        -106 => -1009,
        -105 | -137 => -1003,
        -102 => -1004,
        -7 | -118 => -1001,
        -100 | -101 | -324 | -21 => -1005,
        -310 => -1007,
        -312 => crate::platform::PORT_KEPT_SHUT,
        _ => return None,
    };
    (ERROR_PAGE.load(Relaxed) && url.starts_with("http")).then(|| error_page_html(url, code, why, OFFLINE_GAME.load(Relaxed)))
}

fn show_error(p: &Rc<Page>, html: &str) {
    let (page, html, url) = (p.clone(), html.to_string(), p.url.borrow().clone());
    call(p, "Page.getFrameTree", json!({}), move |r| {
        if let Ok(r) = r {
            say(&page, "Page.setDocumentContent", json!({ "frameId": r["frameTree"]["frame"]["id"], "html": html }));
        }
    });
    if crate::projects::is_local(&url) && crate::platform::WAIT_FOR_LOCAL_SERVER.load(Relaxed) {
        wait_for_server(p, &url);
    }
}

/// Loads the page again once something answers at its address (`pages.wait_for_local_server`).
fn wait_for_server(p: &Rc<Page>, url: &str) {
    let Some((host, port)) = url::Url::parse(url).ok().and_then(|u| Some((u.host_str()?.trim_matches(['[', ']']).to_string(), u.port_or_known_default()?))) else { return };
    let ours = std::sync::Arc::new(());
    let (id, waits) = (p.id, std::sync::Arc::downgrade(&ours));
    p.awaits.replace(Some(ours));
    std::thread::spawn(move || {
        use std::net::{TcpStream, ToSocketAddrs};
        let wait = std::time::Duration::from_millis(700);
        loop {
            std::thread::sleep(wait);
            if waits.strong_count() == 0 {
                return;
            }
            if (host.as_str(), port).to_socket_addrs().into_iter().flatten().any(|at| TcpStream::connect_timeout(&at, wait).is_ok()) {
                return crate::platform::on_main(move || {
                    if waits.strong_count() > 0 {
                        tell(id, json!({ "do": "reload", "hard": false }));
                    }
                });
            }
        }
    });
}

/// An agent uses this page: for a while it believes that it has the focus, as a page in front does. Without it, a site's
/// Copy button fails and its menus close by themselves while you work in another tab or app.
pub fn agent_at_work(wv: &wry::WebView) {
    use wry::WebViewExtMacOS;
    if !running() {
        return;
    }
    let Some(p) = of(Retained::as_ptr(&wv.webview()) as *mut AnyObject) else { return };
    let n = p.agent_acts.get() + 1;
    p.agent_acts.set(n);
    say(&p, "Emulation.setFocusEmulationEnabled", json!({ "enabled": true }));
    crate::platform::later(20_000, move || {
        if p.open.get() && p.agent_acts.get() == n {
            say(&p, "Emulation.setFocusEmulationEnabled", json!({ "enabled": false }));
        }
    });
}

/// A view's page is made with its first load, which wry asks for while it builds the view.
fn first_load(view: This) -> Option<Rc<Page>> {
    let on = NEXT.take()?;
    let id = IDS.with(|n| n.replace(n.get() + 1));
    let page = Rc::new(Page {
        id, view, on, open: Cell::new(false), url: RefCell::default(), title: RefCell::default(), loading: Cell::new(true), back: Cell::new(false), forward: Cell::new(false),
        zoom: Cell::new(1.0), dark: Cell::new(false), devtools: Cell::new(false), camera: Cell::new(false), microphone: Cell::new(false), full: RefCell::new(None), waiting: RefCell::default(),
        history: RefCell::default(), filters: RefCell::default(), first_host: RefCell::default(), cover: RefCell::default(), blank_first: Cell::new(false), first_cookies: RefCell::default(), first_headers: RefCell::default(), signed_in: RefCell::default(),
        failed: RefCell::default(), awaits: RefCell::default(), process: Cell::new(0), frame_processes: RefCell::default(), storage: RefCell::default(), agent_acts: Cell::new(0), pinched: Cell::new(false), been: RefCell::default(), scroll: Cell::new((0.0, 0.0)), closing: Cell::new(false),
    });
    PAGES.with_borrow_mut(|p| p.insert(id, page.clone()));
    Some(page)
}

/// wry lets go of the view: the page goes with it.
extern "C-unwind" fn close(this: This, _: Sel) {
    if let Some(p) = of(this) {
        PAGES.with_borrow_mut(|m| m.remove(&p.id));
        FRAMES.with_borrow_mut(|f| f.remove(&p.id));
        for (_, done) in p.waiting.take() {
            done(Err("the page closed".into()));
        }
        if let (true, Some(l)) = (p.open.get(), library()) {
            (l.close)(p.id);
        }
    }
    let _: () = unsafe { msg_send![super(this, wry::WryWebView::class()), _close] };
}

extern "C-unwind" fn load_request(this: This, _: Sel, request: This) -> This {
    let Some(p) = of(this).or_else(|| first_load(this)) else { return std::ptr::null_mut() };
    let (url, headers) = unsafe {
        let url: This = msg_send![request, URL];
        let fields: This = msg_send![request, allHTTPHeaderFields];
        let names: This = if fields.is_null() { fields } else { msg_send![fields, allKeys] };
        let n: usize = if names.is_null() { 0 } else { msg_send![names, count] };
        let headers: Vec<(String, String)> = (0..n)
            .map(|i| {
                let name: This = msg_send![names, objectAtIndex: i];
                (text(name), text(msg_send![fields, objectForKey: name]))
            })
            .collect();
        (if url.is_null() { String::new() } else { text(msg_send![url, absoluteString]) }, headers)
    };
    load_url(&p, &url, headers);
    std::ptr::null_mut()
}

extern "C-unwind" fn load_html(this: This, _: Sel, html: This, _base: This) -> This {
    if let Some(p) = of(this) {
        let html: String = url::form_urlencoded::byte_serialize(text(html).as_bytes()).collect::<String>().replace('+', "%20");
        load_url(&p, &format!("data:text/html;charset=utf-8,{html}"), vec![]);
    }
    std::ptr::null_mut()
}

fn load_url(p: &Rc<Page>, url: &str, headers: Vec<(String, String)>) {
    p.url.replace(url.to_string());
    p.loading.set(true);
    if p.open.replace(true) {
        return tell(p.id, json!({ "do": "load", "url": url, "headers": headers }));
    }
    let size: NSRect = unsafe { msg_send![p.view, bounds] };
    let profile = if p.on.profile.is_empty() { String::new() } else { crate::chromium::profile_folder(&p.on.profile) };
    let cookies = p.on.cookies.clone();
    let mut scripts: Vec<_> = scripts(p.view).into_iter().map(|(source, main_only)| wait_in_popup(source, main_only)).collect();
    // The first page is on its way before Chromium takes any calls, so its filters go in with Valerie's own scripts. They
    // check the site themselves, and do nothing on the ones that come after.
    if FILTERS_READ.load(Relaxed) && crate::blocking::on_for(url) {
        p.first_host.replace(crate::filters::host_of(url).to_ascii_lowercase());
        scripts.extend(crate::blocking::page_script(url, true).map(|s| (s, false)));
    }
    let blank = !cookies.is_empty() || storage_from_webkit(p, url).is_some() || crate::streaming::source().is_some() || logins_to_bring(p);
    p.blank_first.set(blank);
    if blank {
        p.first_headers.replace(headers.clone());
        p.first_cookies.replace(Some(cookies.clone()));
    }
    let config = json!({
        "url": if blank { "about:blank" } else { url }, "headers": headers, "width": size.size.width.max(1.0) as i64, "height": size.size.height.max(1.0) as i64,
        "profile": profile, "scripts": scripts,
    });
    if let (Some(l), Ok(config)) = (library(), CString::new(config.to_string())) {
        unsafe { (l.open)(p.id, p.view as *mut c_void, config.as_ptr()) };
    }
    say(p, "Page.enable", json!({}));
    if let Some(agent) = &p.on.user_agent {
        say(p, "Emulation.setUserAgentOverride", crate::chromium::agent_override(agent));
    }
    if p.dark.get() {
        prefer_dark(p);
    }
}

const COVER_WORLD: &str = "valerie-streaming";

fn cover_script(js: &str) -> Value {
    json!({ "source": js, "worldName": COVER_WORLD, "runImmediately": true })
}

/// A DevTools call whose answer doesn't matter, to a page or (`path`) a frame of it that has a process of its own.
fn ask_frame(id: u64, path: &[String], method: &str, params: Value) {
    let n = CALLS.with(|c| c.replace(c.get() + 1));
    let (mut method, mut params) = (method.to_string(), params);
    for session in path.iter().rev() {
        params = json!({ "sessionId": session, "message": json!({ "id": n, "method": method, "params": params }).to_string() });
        method = "Target.sendMessageToTarget".into();
    }
    tell(id, json!({ "do": "cdp", "req": n, "method": method, "params": params }));
}

/// Hear of frames that open (cover_frames). Chromium could hold them until they have the script, but some then stay blank.
fn watch_frames(id: u64, path: &[String], on: bool) {
    ask_frame(id, path, "Target.setAutoAttach", json!({ "autoAttach": on, "waitForDebuggerOnStart": false, "flatten": false }));
}

fn cover_in(id: u64, path: &[String], js: &str) {
    ask_frame(id, path, "Page.enable", json!({}));
    ask_frame(id, path, "Page.addScriptToEvaluateOnNewDocument", cover_script(js));
    watch_frames(id, path, true);
}

/// Not at once: Chromium is still telling of the event, and mustn't be asked for something in the middle of that.
fn cover_frames_soon(id: u64, v: Value) {
    crate::platform::later(0, move || cover_frames(id, &[], &v));
}

/// A frame (or worker) of another process came, went, or passed on that one inside it did.
fn cover_frames(id: u64, path: &[String], v: &Value) {
    let Some(session) = v["params"]["sessionId"].as_str() else { return };
    let inside: Vec<String> = path.iter().cloned().chain([session.to_string()]).collect();
    match v["method"].as_str().unwrap_or_default() {
        "Target.attachedToTarget" => {
            if let Some(js) = crate::streaming::source().filter(|_| v["params"]["targetInfo"]["type"] == "iframe") {
                cover_in(id, &inside, &js);
                FRAMES.with_borrow_mut(|f| f.entry(id).or_default().push(inside.clone()));
            }
        }
        "Target.detachedFromTarget" => FRAMES.with_borrow_mut(|f| {
            if let Some(all) = f.get_mut(&id) {
                all.retain(|p| !p.starts_with(&inside));
            }
        }),
        "Target.receivedMessageFromTarget" => {
            if let Some(m) = v["params"]["message"].as_str().and_then(|m| serde_json::from_str::<Value>(m).ok()).filter(|m| m["method"].is_string()) {
                cover_frames(id, &inside, &m);
            }
        }
        _ => {}
    }
}

/// Streaming mode's script, in a world of its own from the page's first moment, and in the page that's there now.
fn cover(p: &Rc<Page>, js: &str, done: impl FnOnce() + 'static) {
    let page = p.clone();
    watch_frames(p.id, &[], true);
    call(p, "Page.addScriptToEvaluateOnNewDocument", cover_script(js), move |r| {
        if let Ok(r) = r {
            page.cover.replace(r["identifier"].as_str().map(str::to_string));
        }
        done();
    });
}

fn uncover(p: &Rc<Page>) {
    let page = p.clone();
    call(p, "Page.getFrameTree", json!({}), move |r| {
        let mut left: Vec<Value> = r.into_iter().map(|r| r["frameTree"].clone()).collect();
        while let Some(f) = left.pop() {
            left.extend(f["childFrames"].as_array().into_iter().flatten().cloned());
            let there = page.clone();
            // The world that the script runs in: asking for it by name gives the same one.
            call(&page, "Page.createIsolatedWorld", json!({ "frameId": f["frame"]["id"], "worldName": COVER_WORLD }), move |r| {
                if let Ok(r) = r {
                    say(&there, "Runtime.evaluate", json!({ "contextId": r["executionContextId"], "expression": "globalThis.valerieStreaming && globalThis.valerieStreaming()" }));
                }
            });
        }
    });
}

/// Streaming mode on (its script) or off, in every page and pop-up window.
pub fn stream(js: Option<&str>) {
    let stop = format!("document.dispatchEvent(new Event({}))", json!(crate::streaming::stop_event()));
    for (id, frames) in FRAMES.take() {
        for path in &frames {
            ask_frame(id, path, "Runtime.evaluate", json!({ "expression": stop }));
        }
    }
    let pages: Vec<Rc<Page>> = PAGES.with_borrow(|p| p.values().cloned().collect());
    for p in pages.iter().filter(|p| p.open.get()) {
        if let Some(id) = p.cover.take() {
            say(p, "Page.removeScriptToEvaluateOnNewDocument", json!({ "identifier": id }));
            watch_frames(p.id, &[], false);
            // A new one ends the old one by itself.
            if js.is_none() {
                uncover(p);
            }
        }
        if let Some(js) = js {
            cover(p, js, || {});
        }
    }
    for (id, named, cover) in POPUPS.with_borrow_mut(|p| p.iter_mut().map(|(n, p)| (*n, p.id, p.cover.take())).collect::<Vec<_>>()) {
        if let Some(cover) = cover {
            ask_frame(id, &[], "Page.removeScriptToEvaluateOnNewDocument", json!({ "identifier": cover }));
        }
        watch_frames(id, &[], false);
        tell(id, json!({ "do": "run", "js": stop }));
        if let Some(js) = js {
            cover_popup(id, named, js);
        }
    }
}

/// As `cover_in`, and remembers which script to take out again.
fn cover_popup(number: u64, named: u64, js: &str) {
    ask_frame(number, &[], "Page.enable", json!({}));
    ask_popup(named, "Page.addScriptToEvaluateOnNewDocument", cover_script(js), move |r| {
        let cover = r.ok().and_then(|r| r["identifier"].as_str().map(str::to_string));
        POPUPS.with_borrow_mut(|p| p.get_mut(&number).into_iter().for_each(|p| p.cover = cover.clone()));
    });
    watch_frames(number, &[], true);
}

/// Set in a pop-up's window while its first, empty page shows.
const WAITS: &str = "__valerieWaits";

/// A site's pop-up opens on an empty page, and Chromium keeps that page's window for the real one while it swaps the document.
/// The page script would watch the wrong document, so it waits: for `late`, or for its opener to write into the empty page.
fn wait_in_popup(source: String, main_only: bool) -> (String, bool) {
    if !page_script(&source, main_only) {
        return (source, main_only);
    }
    let waits = format!("(function (run) {{ if (window !== top || !window.opener || location.href !== 'about:blank') return run(); \
        const first = document, w = window; w.{WAITS} = true; \
        Object.defineProperty(w, 'ipc', {{ value: w.ipc, writable: false, configurable: false }}); \
        const t = setInterval(() => {{ const there = document === first && document.body && document.body.firstElementChild; \
        if (document !== first || there) clearInterval(t); if (there) {{ delete w.{WAITS}; run(); }} }}, 20); }})(function () {{\n{source}\n}});");
    (waits, main_only)
}

/// The same script for the document that comes next, or for the one that's there when a fast site was quicker. That page may
/// already run, so it finds `window.ipc` locked.
fn late(source: &str, main_only: bool) -> Option<String> {
    // The empty page has no passkeys to replace yet (ui/hide-passkeys.js, ui/phone-passkeys.js).
    if source.starts_with("// Runs in") && source.contains("CredentialsContainer") {
        return Some(format!("if (window === top && location.href !== 'about:blank' && !window.__valeriePasskey) {{\n{source}\n}}"));
    }
    page_script(source, main_only).then(|| format!("if (window === top && window.{WAITS} && location.href !== 'about:blank') {{ delete window.{WAITS};\n{source}\n}}"))
}

/// Valerie's own script for the page itself (content.js).
fn page_script(source: &str, main_only: bool) -> bool {
    main_only && source.starts_with("(function (CFG) {")
}

/// One at a time: Chromium refuses the whole lot when it doesn't like one. `done` hears how many it took.
fn put_cookies(p: &Page, cookies: Vec<Value>, done: impl FnOnce(usize) + 'static) {
    let (left, taken, done) = (Cell::new(cookies.len()), Cell::new(0), Cell::new(Some(done)));
    if cookies.is_empty() {
        return done.take().into_iter().for_each(|d| d(0));
    }
    let heard = Rc::new(move |ok: bool| {
        left.set(left.get() - 1);
        taken.set(taken.get() + ok as usize);
        // Only the last answer takes `done`: taken at the first one, it would never be called.
        if left.get() == 0 {
            done.take().into_iter().for_each(|d| d(taken.get()));
        }
    });
    for c in cookies {
        let heard = heard.clone();
        call(p, "Network.setCookie", c, move |r| heard(r.is_ok_and(|r| r["success"] != false)));
    }
}

/// The scripts Valerie gave the view for each page, as [source, only the page itself]. wry's own first one is left out: it
/// makes `window.ipc` out of WebKit's messages, and Chromium's side has its own. So are those that WebKit adds for extensions.
fn scripts(view: *mut AnyObject) -> Vec<(String, bool)> {
    unsafe {
        let config: This = msg_send![view, configuration];
        let controller: This = msg_send![config, userContentController];
        let all: This = msg_send![controller, userScripts];
        let n: usize = msg_send![all, count];
        (0..n)
            .map(|i| -> This { msg_send![all, objectAtIndex: i] })
            .filter(|s| !objc2::ffi::objc_getAssociatedObject(*s, sel!(valeriePageScript).name().as_ptr().cast()).is_null())
            .map(|s| {
                (text(msg_send![s, source]), msg_send![s, isForMainFrameOnly])
            })
            .filter(|(source, _)| !source.starts_with("Object.defineProperty(window, 'ipc'") && crate::streaming::source().as_deref() != Some(source))
            .collect()
    }
}

fn order(this: This, command: Value) {
    if let Some(p) = of(this) {
        tell(p.id, command);
    }
}

fn load_again(this: This, hard: bool) {
    let Some(p) = of(this) else { return };
    // Blocking was turned off for the site whose filters came with the view: only a new one is without them.
    let url = p.url.borrow().clone();
    if !p.first_host.borrow().is_empty() && !crate::blocking::on_for(&url) {
        return (p.on.send)(UserEvent::Chromium(crate::app::chromium_ui::Event::Rebuild(p.on.target)));
    }
    tell(p.id, json!({ "do": "reload", "hard": hard }));
}

extern "C-unwind" fn reload(this: This, _: Sel) -> This {
    load_again(this, false);
    std::ptr::null_mut()
}

extern "C-unwind" fn hard_reload(this: This, _: Sel) -> This {
    load_again(this, true);
    std::ptr::null_mut()
}

extern "C-unwind" fn stop_loading(this: This, _: Sel) {
    order(this, json!({ "do": "stop" }));
}

/// Chromium doesn't say how far a page is pinched, only `platform::undo_pinch` asks, and to it all that counts is whether.
extern "C-unwind" fn magnification(this: This, _: Sel) -> f64 {
    if of(this).is_some_and(|p| p.pinched.get()) { 2.0 } else { 1.0 }
}

extern "C-unwind" fn unpinch(this: This, _: Sel, _to: f64) {
    if let Some(p) = of(this) {
        p.pinched.set(false);
        say(&p, "Emulation.resetPageScaleFactor", json!({}));
    }
}

extern "C-unwind" fn go_back(this: This, _: Sel) -> This {
    step(this, false);
    std::ptr::null_mut()
}

extern "C-unwind" fn go_forward(this: This, _: Sel) -> This {
    step(this, true);
    std::ptr::null_mut()
}

fn step(this: This, forward: bool) {
    let Some(p) = of(this) else { return };
    // Chromium's own back skips pages that sent you on by themselves, so it goes first.
    if if forward { p.forward.get() } else { p.back.get() } {
        tell(p.id, json!({ "do": if forward { "forward" } else { "back" } }));
    } else if can_step(&p, forward) {
        go(&p, if forward { 1 } else { -1 });
    }
}

fn can_step(p: &Page, forward: bool) -> bool {
    let been = p.been.borrow();
    if forward { p.forward.get() || !been.after.is_empty() } else { p.back.get() || !been.before.is_empty() }
}

extern "C-unwind" fn can_go_back(this: This, _: Sel) -> Bool {
    of(this).is_some_and(|p| can_step(&p, false)).into()
}

extern "C-unwind" fn can_go_forward(this: This, _: Sel) -> Bool {
    of(this).is_some_and(|p| can_step(&p, true)).into()
}

extern "C-unwind" fn is_loading(this: This, _: Sel) -> Bool {
    of(this).is_some_and(|p| p.loading.get()).into()
}

extern "C-unwind" fn address(this: This, _: Sel) -> This {
    // wry can't do without an address.
    let url = of(this).map(|p| p.url.borrow().clone()).filter(|u| !u.is_empty()).unwrap_or_else(|| "about:blank".into());
    unsafe {
        let made: This = msg_send![class!(NSURL), URLWithString: &*NSString::from_str(&url)];
        if made.is_null() { msg_send![class!(NSURL), URLWithString: &*NSString::from_str("about:blank")] } else { made }
    }
}

extern "C-unwind" fn title(this: This, _: Sel) -> This {
    let title = of(this).map(|p| p.title.borrow().clone()).unwrap_or_default();
    Retained::autorelease_ptr(NSString::from_str(&title)) as This
}

extern "C-unwind" fn zoom(this: This, _: Sel) -> f64 {
    of(this).map_or(1.0, |p| p.zoom.get())
}

extern "C-unwind" fn set_zoom(this: This, _: Sel, factor: f64) {
    if let Some(p) = of(this) {
        p.zoom.set(factor);
        tell(p.id, json!({ "do": "zoom", "factor": factor }));
    }
}

/// The view's look decides whether sites are asked for their dark one (`platform::prefer_dark`).
extern "C-unwind" fn set_appearance(this: This, _: Sel, look: This) {
    if let Some(p) = of(this) {
        let dark = !look.is_null() && text(unsafe { msg_send![look, name] }).contains("Dark");
        if p.dark.replace(dark) != dark && p.open.get() {
            prefer_dark(&p);
        }
    }
    let _: () = unsafe { msg_send![super(this, wry::WryWebView::class()), setAppearance: look] };
}

fn prefer_dark(p: &Page) {
    let features = if p.dark.get() { json!([{ "name": "prefers-color-scheme", "value": "dark" }]) } else { json!([]) };
    say(p, "Emulation.setEmulatedMedia", json!({ "features": features }));
}

type Done = Block<dyn Fn(*mut AnyObject, *mut AnyObject)>;

fn error(code: isize, why: &str) -> Retained<AnyObject> {
    unsafe {
        let info: This = msg_send![class!(NSDictionary), dictionaryWithObject: &*NSString::from_str(why), forKey: &*NSString::from_str("NSLocalizedDescription")];
        msg_send![class!(NSError), errorWithDomain: &*NSString::from_str("WKErrorDomain"), code: code, userInfo: info]
    }
}

/// Keeps a block for later. None for one that wasn't given.
unsafe fn keep(done: *mut Done) -> Option<RcBlock<dyn Fn(*mut AnyObject, *mut AnyObject)>> {
    done.as_ref().map(|d| d.copy())
}

extern "C-unwind" fn evaluate(this: This, _: Sel, js: This, done: *mut Done) {
    let (Some(p), js) = (of(this), text(js)) else { return };
    let Some(done) = (unsafe { keep(done) }) else { return tell(p.id, json!({ "do": "run", "js": js })) };
    call(&p, "Runtime.evaluate", json!({ "expression": js, "returnByValue": true, "userGesture": true }), move |r| {
        let null = std::ptr::null_mut();
        match r {
            // 4 is what WebKit says when a script threw.
            Ok(r) if !r["exceptionDetails"].is_null() => {
                let why = r["exceptionDetails"]["exception"]["description"].as_str().or(r["exceptionDetails"]["text"].as_str()).unwrap_or("the script failed").to_string();
                crate::log::verbose("chromium", format!("a script failed: {}", why.lines().next().unwrap_or_default()));
                done.call((null, Retained::as_ptr(&error(4, &why)) as This));
            }
            Ok(r) => match r["result"].get("value").filter(|v| !v.is_null()).and_then(object) {
                Some(value) => done.call((Retained::as_ptr(&value) as This, null)),
                None => done.call((null, null)),
            },
            Err(why) => {
                crate::log::verbose("chromium", format!("a script didn't run: {why}"));
                done.call((null, Retained::as_ptr(&error(2, &why)) as This));
            }
        }
    });
}

/// JSON as Foundation's objects.
fn object(v: &Value) -> Option<Retained<AnyObject>> {
    let bytes = v.to_string();
    unsafe {
        let data: This = msg_send![class!(NSData), dataWithBytes: bytes.as_ptr().cast::<c_void>(), length: bytes.len()];
        let made: This = msg_send![class!(NSJSONSerialization), JSONObjectWithData: data, options: 4usize, error: std::ptr::null_mut::<This>()];
        Retained::retain(made)
    }
}

/// NSData from the base64 that the DevTools protocol sends files as.
fn data(r: Result<Value, String>) -> Result<Retained<AnyObject>, String> {
    let r = r?;
    let encoded = NSString::from_str(r["data"].as_str().ok_or("no picture came back")?);
    unsafe {
        let data: This = msg_send![class!(NSData), alloc];
        let data: This = msg_send![data, initWithBase64EncodedString: &*encoded, options: 0usize];
        Retained::from_raw(data).ok_or_else(|| "the picture couldn't be read".to_string())
    }
}

fn give(done: &RcBlock<dyn Fn(*mut AnyObject, *mut AnyObject)>, made: Result<Retained<AnyObject>, String>) {
    match made {
        Ok(o) => done.call((Retained::as_ptr(&o) as This, std::ptr::null_mut())),
        Err(why) => {
            crate::log::line("chromium", format!("couldn't capture a page: {why}"));
            done.call((std::ptr::null_mut(), Retained::as_ptr(&error(1, &why)) as This));
        }
    }
}

extern "C-unwind" fn snapshot(this: This, _: Sel, config: This, done: *mut Done) {
    let (Some(p), Some(done)) = (of(this), unsafe { keep(done) }) else { return };
    let (wide, view): (f64, NSRect) = unsafe {
        let n: This = if config.is_null() { config } else { msg_send![config, snapshotWidth] };
        (if n.is_null() { 0.0 } else { msg_send![n, doubleValue] }, msg_send![this, bounds])
    };
    let scale: f64 = unsafe {
        let window: This = msg_send![this, window];
        if window.is_null() { 2.0 } else { msg_send![window, backingScaleFactor] }
    };
    call(&p, "Page.captureScreenshot", json!({ "format": "png", "optimizeForSpeed": true }), move |r| {
        let image = data(r).and_then(|png| unsafe {
            let image: This = msg_send![class!(NSImage), alloc];
            let image: This = msg_send![image, initWithData: &*png];
            let image = Retained::from_raw(image).ok_or("the picture couldn't be read")?;
            if wide <= 0.0 || view.size.width <= 0.0 {
                return Ok(image);
            }
            // Drawn at the width that was asked for, like WebKit's. In 8 bits: drawing on an image of the screen's kind (16 bits
            // on newer Macs) takes ten times as long.
            let size = NSSize::new(wide, (view.size.height * wide / view.size.width).round());
            let across = (size.width * scale).round() as isize;
            let down = (size.height * scale).round() as isize;
            let none = std::ptr::null_mut::<*mut u8>();
            let sheet: This = msg_send![class!(NSBitmapImageRep), alloc];
            let sheet: This = msg_send![sheet, initWithBitmapDataPlanes: none, pixelsWide: across, pixelsHigh: down, bitsPerSample: 8isize, samplesPerPixel: 4isize,
                hasAlpha: true, isPlanar: false, colorSpaceName: &*NSString::from_str("NSCalibratedRGBColorSpace"), bytesPerRow: 0isize, bitsPerPixel: 0isize];
            let sheet = Retained::from_raw(sheet).ok_or("no room for the picture")?;
            let srgb: This = msg_send![class!(NSColorSpace), sRGBColorSpace];
            let tagged: This = msg_send![&*sheet, bitmapImageRepByRetaggingWithColorSpace: srgb];
            let sheet = Retained::retain(tagged).unwrap_or(sheet);
            let () = msg_send![&*sheet, setSize: size];
            let context: This = msg_send![class!(NSGraphicsContext), graphicsContextWithBitmapImageRep: &*sheet];
            let () = msg_send![class!(NSGraphicsContext), saveGraphicsState];
            let () = msg_send![class!(NSGraphicsContext), setCurrentContext: context];
            let zero = NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(0.0, 0.0));
            let () = msg_send![&*image, drawInRect: NSRect::new(NSPoint::new(0.0, 0.0), size), fromRect: zero, operation: 1usize, fraction: 1.0f64];
            let () = msg_send![class!(NSGraphicsContext), restoreGraphicsState];
            let small: This = msg_send![class!(NSImage), alloc];
            let small: This = msg_send![small, initWithSize: size];
            let small = Retained::from_raw(small).ok_or("no room for the picture")?;
            let () = msg_send![&*small, addRepresentation: &*sheet];
            Ok(small)
        });
        give(&done, image);
    });
}

/// The whole page on one long sheet, looking as it does on screen.
extern "C-unwind" fn pdf(this: This, _: Sel, _config: This, done: *mut Done) {
    let (Some(p), Some(done)) = (of(this), unsafe { keep(done) }) else { return };
    let page = p.clone();
    call(&p, "Page.getLayoutMetrics", json!({}), move |r| {
        let size = match r {
            Ok(r) => r["cssContentSize"].clone(),
            Err(e) => return give(&done, Err(e)),
        };
        let inches = |k: &str| (size[k].as_f64().unwrap_or(800.0) / 96.0).max(1.0);
        say(&page, "Emulation.setEmulatedMedia", json!({ "media": "screen" }));
        let params = json!({ "printBackground": true, "paperWidth": inches("width"), "paperHeight": inches("height") + 0.01, "marginTop": 0, "marginBottom": 0, "marginLeft": 0, "marginRight": 0 });
        let after = page.clone();
        call(&page, "Page.printToPDF", params, move |r| {
            say(&after, "Emulation.setEmulatedMedia", json!({ "media": "" }));
            if after.dark.get() {
                prefer_dark(&after);
            }
            give(&done, data(r));
        });
    });
}

/// Chromium has its own print panel, so there's no operation for AppKit to run.
extern "C-unwind" fn print(this: This, _: Sel, _info: This) -> This {
    order(this, json!({ "do": "print" }));
    std::ptr::null_mut()
}

// The tab's history, as the few methods of WebKit's list that Valerie uses.
extern "C-unwind" fn history(this: This, _: Sel) -> This {
    let class = class_with(c"ValerieChromiumHistory", class!(NSObject), |c| unsafe {
        c.add_ivar::<Cell<u64>>(c"page");
        c.add_method(sel!(itemAtIndex:), history_item as extern "C-unwind" fn(_, _, _) -> _);
    });
    let Some(p) = of(this) else { return std::ptr::null_mut() };
    let list = new(class);
    unsafe { class.instance_variable(c"page").expect("added above").load::<Cell<u64>>(&list).set(p.id) };
    Retained::autorelease_ptr(list)
}

extern "C-unwind" fn history_item(this: This, _: Sel, steps: isize) -> This {
    let id = unsafe { (*this).class().instance_variable(c"page").expect("a list has a page").load::<Cell<u64>>(&*this).get() };
    let found = page(id).and_then(|p| {
        let (all, now) = places(&p);
        all.get(now.checked_add_signed(steps)?).cloned()
    });
    let Some((_, title, url)) = found else { return std::ptr::null_mut() };
    // A dictionary answers `URL` and `title` only through a class of its own.
    let class = class_with(c"ValerieChromiumHistoryItem", class!(NSObject), |c| unsafe {
        c.add_ivar::<Cell<isize>>(c"steps");
        c.add_ivar::<Cell<*mut AnyObject>>(c"url");
        c.add_ivar::<Cell<*mut AnyObject>>(c"name");
        c.add_method(sel!(URL), item_url as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(title), item_title as extern "C-unwind" fn(_, _) -> _);
    });
    let item = new(class);
    unsafe {
        let set = |name: &CStr, value: This| class.instance_variable(name).expect("added above").load::<Cell<*mut AnyObject>>(&item).set(value);
        class.instance_variable(c"steps").expect("added above").load::<Cell<isize>>(&item).set(steps);
        // Autoreleased, like the item: it's read right away.
        set(c"url", msg_send![class!(NSURL), URLWithString: &*NSString::from_str(&url)]);
        set(c"name", Retained::autorelease_ptr(NSString::from_str(&title)) as This);
    }
    Retained::autorelease_ptr(item)
}

fn item_part(this: This, name: &CStr) -> This {
    unsafe { (*this).class().instance_variable(name).expect("an item has it").load::<Cell<*mut AnyObject>>(&*this).get() }
}

extern "C-unwind" fn item_url(this: This, _: Sel) -> This {
    item_part(this, c"url")
}

extern "C-unwind" fn item_title(this: This, _: Sel) -> This {
    item_part(this, c"name")
}

extern "C-unwind" fn go_to(this: This, _: Sel, item: This) -> This {
    if let (Some(p), false) = (of(this), item.is_null()) {
        go(&p, unsafe { (*item).class().instance_variable(c"steps").map_or(0, |i| i.load::<Cell<isize>>(&*item).get()) });
    }
    std::ptr::null_mut()
}

extern "C-unwind" fn camera(this: This, _: Sel) -> isize {
    of(this).is_some_and(|p| p.camera.get()) as isize
}

extern "C-unwind" fn microphone(this: This, _: Sel) -> isize {
    of(this).is_some_and(|p| p.microphone.get()) as isize
}

/// 1 of the mask is the page's sound.
extern "C-unwind" fn set_muted(this: This, _: Sel, what: usize) {
    order(this, json!({ "do": "mute", "on": what & 1 != 0 }));
}

/// WKFullscreenState: 0 no, 2 yes.
extern "C-unwind" fn fullscreen_state(this: This, _: Sel) -> isize {
    of(this).map_or(0, |p| if p.full.borrow().is_some() { 2 } else { 0 })
}

extern "C-unwind" fn inspector(this: This, _: Sel) -> This {
    this
}

extern "C-unwind" fn show_devtools(this: This, _: Sel) {
    if let Some(p) = of(this) {
        p.devtools.set(true);
        tell(p.id, json!({ "do": "devtools", "open": true }));
    }
}

extern "C-unwind" fn close_devtools(this: This, _: Sel) {
    if let Some(p) = of(this) {
        p.devtools.set(false);
        tell(p.id, json!({ "do": "devtools", "open": false }));
    }
}

extern "C-unwind" fn devtools_open(this: This, _: Sel) -> Bool {
    of(this).is_some_and(|p| p.devtools.get()).into()
}

extern "C-unwind" fn take_focus(this: This, _: Sel) -> Bool {
    // Once this has the keyboard, on the next turn: handing it on in the middle of being given it goes wrong.
    if let Some(id) = of(this).map(|p| p.id) {
        let later = RcBlock::new(move || tell(id, json!({ "do": "focus", "on": true })));
        unsafe {
            let queue: This = msg_send![class!(NSOperationQueue), mainQueue];
            let _: () = msg_send![queue, addOperationWithBlock: &*later];
        }
    }
    Bool::YES
}

extern "C-unwind" fn key_event(this: This, key: Sel, event: This) {
    unsafe {
        // A key pressed in the moment before Chromium has the keyboard. One that it passes on isn't sent back.
        let window: This = msg_send![this, window];
        let first: This = if window.is_null() { window } else { msg_send![window, firstResponder] };
        let inner = event_view(this, None);
        if first == this && inner != this {
            if key == sel!(keyDown:) {
                let _: () = msg_send![inner, keyDown: event];
            } else {
                let _: () = msg_send![inner, keyUp: event];
            }
        }
    }
}

extern "C-unwind" fn ignore(_: This, _: Sel, _event: This) {}

extern "C-unwind" fn yes(_: This, _: Sel) -> Bool {
    Bool::YES
}

// ---------------------------------------------------------------- cookies and site data

/// The process that a page is in and those of its frames from other sites, as far as it's known. Asks again, for the next look:
/// a page that comes back from the Back history doesn't say so.
pub fn processes(wv: &wry::WebView) -> Option<(u32, Vec<u32>)> {
    use wry::WebViewExtMacOS;
    let p = running().then(|| of(Retained::as_ptr(&wv.webview()) as This))??;
    tell(p.id, json!({ "do": "process" }));
    let pid = p.process.get();
    (pid > 0).then(|| (pid, p.frame_processes.borrow().iter().copied().filter(|f| *f != pid).collect()))
}

/// Puts cookies in the page's own jar (its profile's). `done` hears how many.
pub fn set_cookies(wv: &wry::WebView, cookies: Vec<Value>, done: impl FnOnce(usize) + 'static) {
    use wry::WebViewExtMacOS;
    match of(Retained::as_ptr(&wv.webview()) as This) {
        Some(p) => put_cookies(&p, cookies, done),
        None => done(0),
    }
}

/// Removes a site's cookies and storage in the page's profile.
pub fn clear_site(wv: &wry::WebView, host: &str, done: impl FnOnce(bool) + 'static) {
    use wry::WebViewExtMacOS;
    let Some(p) = of(Retained::as_ptr(&wv.webview()) as This) else { return done(false) };
    let (host, page) = (host.trim_start_matches("www.").to_string(), p.clone());
    let addresses = [format!("https://{host}/"), format!("https://www.{host}/"), format!("http://{host}/")];
    call(&p, "Network.getCookies", json!({ "urls": addresses }), move |r| {
        for c in r.ok().and_then(|r| r["cookies"].as_array().cloned()).unwrap_or_default() {
            say(&page, "Network.deleteCookies", json!({ "name": c["name"], "domain": c["domain"], "path": c["path"] }));
        }
        say(&page, "Storage.clearDataForOrigin", json!({ "origin": format!("https://www.{host}"), "storageTypes": "all" }));
        call(&page, "Storage.clearDataForOrigin", json!({ "origin": format!("https://{host}"), "storageTypes": "all" }), move |r| done(r.is_ok()));
    });
}

/// Signs a profile out of these sites. Only an open page of it can do that; `done` is called when it has.
pub fn forget_sites(profile: &str, sites: std::collections::BTreeSet<String>, done: impl FnOnce() + 'static) {
    let Some(p) = PAGES.with_borrow(|p| p.values().find(|p| p.on.profile == profile && p.open.get()).cloned()) else { return };
    let page = p.clone();
    let of_them = move |r: &Value| -> Vec<Value> {
        let host = |c: &Value| c["domain"].as_str().unwrap_or_default().trim_start_matches('.').to_ascii_lowercase();
        r["cookies"].as_array().into_iter().flatten().filter(|c| sites.contains(crate::filters::base_domain(&host(c)))).cloned().collect()
    };
    call(&p, "Network.getAllCookies", json!({}), move |r| {
        let Ok(r) = r else { return };
        for c in of_them(&r) {
            say(&page, "Network.deleteCookies", json!({ "name": c["name"], "domain": c["domain"], "path": c["path"] }));
        }
        call(&page, "Network.getAllCookies", json!({}), move |r| {
            if r.is_ok_and(|r| of_them(&r).is_empty()) {
                done();
            }
        });
    });
}

/// Clears what Chromium keeps for a profile: its cache, and with `cookies` its logins. Storage goes at the next start,
/// since Chromium holds those files open until then.
pub fn clear_profile(profile: &str, cookies: bool) {
    if cookies {
        crate::chromium::forget_at_next_start(profile);
    }
    if let Some(p) = PAGES.with_borrow(|p| p.values().find(|p| p.on.profile == profile && p.open.get()).cloned()) {
        if cookies {
            say(&p, "Network.clearBrowserCookies", json!({}));
        }
        say(&p, "Network.clearBrowserCache", json!({}));
    }
}

/// What a site that hasn't been open here keeps in WebKit's localStorage, as a script for its first page.
fn storage_from_webkit(p: &Page, url: &str) -> Option<(String, String, usize)> {
    if !p.on.bring_storage || p.on.profile.is_empty() {
        return None;
    }
    let origin = crate::webkit_storage::origin_of(url)?;
    crate::webkit_storage::script_for(&p.on.profile, &origin).map(|(js, n)| (origin, js, n))
}

fn bring_storage(p: &Rc<Page>, url: &str) {
    let coming = p.storage.borrow().as_ref().map(|(o, _)| o.clone());
    if coming.is_some() && coming == crate::webkit_storage::origin_of(url) {
        return;
    }
    let Some((origin, js, n)) = storage_from_webkit(p, url) else { return };
    crate::log::line("chromium", format!("{origin} finds the {n} things that it keeps in WebKit's storage"));
    p.storage.replace(Some((origin.clone(), None)));
    let page = p.clone();
    call(p, "Page.addScriptToEvaluateOnNewDocument", json!({ "source": js }), move |r| {
        let Some(script) = r.ok().and_then(|r| r["identifier"].as_str().map(str::to_string)) else { return };
        match page.storage.borrow_mut().as_mut().filter(|(o, _)| *o == origin) {
            Some((_, slot)) => *slot = Some(script),
            // The page is there already.
            None => say(&page, "Page.removeScriptToEvaluateOnNewDocument", json!({ "identifier": script })),
        }
    });
}

/// A site's page is there: from now on what it keeps in Chromium counts.
fn storage_is_here(p: &Page, url: &str) {
    if !p.on.bring_storage || p.on.profile.is_empty() || p.failed.borrow().is_some() {
        return;
    }
    let Some(origin) = crate::webkit_storage::origin_of(url) else { return };
    crate::webkit_storage::opened(&p.on.profile, &origin);
    let came = p.storage.borrow_mut().take_if(|(o, _)| *o == origin);
    if let Some((_, Some(script))) = came {
        say(p, "Page.removeScriptToEvaluateOnNewDocument", json!({ "identifier": script }));
    }
}

thread_local!(static BRINGING: RefCell<HashMap<String, Vec<Box<dyn FnOnce()>>>> = RefCell::default());

/// Whether WebKit's logins still have to come to this page's profile.
fn logins_to_bring(p: &Page) -> bool {
    p.on.bring_logins && !p.on.profile.is_empty() && !crate::chromium::has_logins(&p.on.profile)
}

/// Brings them, once a profile, and then goes on. Other pages of the profile wait too: they'd open signed out.
fn bring_logins(p: &Rc<Page>, then: Box<dyn FnOnce()>) {
    if !logins_to_bring(p) {
        return then();
    }
    let profile = p.on.profile.clone();
    let first = BRINGING.with_borrow_mut(|b| {
        let waiting = b.entry(profile.clone()).or_default();
        waiting.push(then);
        waiting.len() == 1
    });
    if !first {
        return;
    }
    let done = Rc::new(move |brought: Option<usize>| {
        match brought {
            Some(n) => {
                crate::chromium::keep_logins(&profile);
                crate::log::line("chromium", format!("brought all {n} cookies of a profile along from WebKit"));
            }
            None => crate::log::line("chromium", "couldn't bring the logins along from WebKit yet"),
        }
        for go in BRINGING.with_borrow_mut(|b| b.remove(&profile)).unwrap_or_default() {
            go();
        }
    });
    // Its tab may close meanwhile, and nothing answers then.
    let (slow, waits) = (done.clone(), p.on.profile.clone());
    crate::platform::later(10_000, move || {
        if BRINGING.with_borrow(|b| b.contains_key(&waits)) {
            slow(None);
        }
    });
    let page = p.clone();
    every_cookie(p.view, move |all| {
        call(&page.clone(), "Network.getAllCookies", json!({}), move |r| {
            let Ok(has) = r else { return done(None) };
            let key = |c: &Value| {
                let domain = c["domain"].as_str().map(str::to_string).unwrap_or_else(|| crate::filters::host_of(c["url"].as_str().unwrap_or_default()).to_string());
                (c["name"].as_str().unwrap_or_default().to_string(), domain.trim_start_matches('.').to_ascii_lowercase(), c["path"].as_str().unwrap_or("/").to_string())
            };
            // A site that was in Chromium before has a newer login there.
            let has: std::collections::HashSet<_> = has["cookies"].as_array().into_iter().flatten().map(key).collect();
            let new = all.into_iter().filter(|c| !has.contains(&key(c))).collect();
            let id = page.id;
            put_cookies(&page, new, move |n| done(PAGES.with_borrow(|p| p.contains_key(&id)).then_some(n)));
        });
    });
}

/// All the cookies that WebKit keeps in a view's profile, the way Chromium takes them.
fn every_cookie(view: This, done: impl FnOnce(Vec<Value>) + 'static) {
    let done = Cell::new(Some(done));
    let got = RcBlock::new(move |all: *mut AnyObject| {
        let Some(done) = done.take() else { return };
        let n: usize = unsafe { msg_send![all, count] };
        let one = |i: usize| unsafe {
            let c: This = msg_send![all, objectAtIndex: i];
            let host = text(msg_send![c, domain]).trim_start_matches('.').to_ascii_lowercase();
            cookie(c, host.as_str().into())
        };
        done((0..n).filter_map(one).collect());
    });
    unsafe {
        let config: This = msg_send![view, configuration];
        let store: This = msg_send![config, websiteDataStore];
        let jar: This = msg_send![store, httpCookieStore];
        let _: () = msg_send![jar, getAllCookies: &*got];
    }
}

/// Cookies from WebKit's jar for a site, the way Chromium takes them. `done` hears them.
pub fn webkit_cookies(wv: &wry::WebView, url: &str, done: impl FnOnce(Vec<Value>) + 'static) {
    use wry::WebViewExtMacOS;
    let site = crate::filters::base_domain(&crate::filters::host_of(url).to_ascii_lowercase()).to_string();
    unsafe {
        let config: This = msg_send![&*wv.webview(), configuration];
        let store: This = msg_send![config, websiteDataStore];
        jar_cookies(msg_send![store, httpCookieStore], Some(site), done);
    }
}

/// The same from any of WebKit's jars, for one site or all of them.
pub unsafe fn jar_cookies(jar: This, site: Option<String>, done: impl FnOnce(Vec<Value>) + 'static) {
    let done = Cell::new(Some(done));
    let got = RcBlock::new(move |all: *mut AnyObject| {
        let Some(done) = done.take() else { return };
        let n: usize = unsafe { msg_send![all, count] };
        done((0..n).filter_map(|i| unsafe { cookie(msg_send![all, objectAtIndex: i], site.as_deref()) }).collect());
    });
    let _: () = msg_send![jar, getAllCookies: &*got];
}

unsafe fn cookie(c: This, site: Option<&str>) -> Option<Value> {
    let domain = text(msg_send![c, domain]);
    let host = domain.trim_start_matches('.').to_ascii_lowercase();
    if site.is_some_and(|s| !crate::filters::site_matches(s, &host)) {
        return None;
    }
    let expires: This = msg_send![c, expiresDate];
    let (secure, http_only): (bool, bool) = (msg_send![c, isSecure], msg_send![c, isHTTPOnly]);
    let same: This = msg_send![c, sameSitePolicy];
    let mut out = json!({
        "name": text(msg_send![c, name]), "value": text(msg_send![c, value]), "path": text(msg_send![c, path]), "secure": secure, "httpOnly": http_only,
        "url": format!("{}://{host}/", if secure { "https" } else { "http" }),
    });
    // A cookie for one host only has no domain: with one, its subdomains would get it too.
    if domain.starts_with('.') {
        out["domain"] = json!(domain);
    }
    if !expires.is_null() {
        let seconds: f64 = msg_send![expires, timeIntervalSince1970];
        out["expires"] = json!(seconds);
    }
    match text(same).to_ascii_lowercase().as_str() {
        "strict" => out["sameSite"] = json!("Strict"),
        "lax" => out["sameSite"] = json!("Lax"),
        _ if secure => out["sameSite"] = json!("None"),
        _ => {}
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::filters::Kind;

    #[test]
    fn sites_hear_the_macs_language() {
        for (mac, sites) in [("de-DE", "de-DE,de"), ("en-US", "en-US,en"), ("en", "en-US,en"), ("zh-Hans-CN", "zh-CN,zh"), ("zh-Hant", "zh-TW,zh"), ("es-419", "es-419,es"), ("fr", "fr"), ("sr-Latn-RS", "sr-RS,sr"), ("", "en-US,en")] {
            assert_eq!(languages(mac), sites, "{mac}");
        }
    }

    #[test]
    fn a_pop_ups_script_waits_for_its_real_page() {
        let own = "(function (CFG) {\nwork\n})({});".to_string();
        let (waits, _) = super::wait_in_popup(own.clone(), true);
        assert!(waits.contains("window.opener") && waits.contains(&own));
        assert!(super::late(&own, true).unwrap().contains(super::WAITS));
        // Scripts for frames, and plugins' own, run as they are.
        assert_eq!(super::wait_in_popup(own.clone(), false), (own.clone(), false));
        assert!(super::late("plugin()", true).is_none());
        for passkeys in [include_str!("../ui/hide-passkeys.js"), include_str!("../ui/phone-passkeys.js")] {
            assert!(super::late(passkeys, false).is_some());
        }
    }

    #[test]
    fn what_was_kept_goes_around_the_page() {
        let kept = [super::KEPT, br#"{"pages":[["One","https://a.test/1"],["Two","https://a.test/2"],["Three","https://a.test/3"]],"now":1,"scroll":[0.0,250.0]}"#].concat();
        let been = super::read_kept(&kept).unwrap();
        assert_eq!(been.before, [("One".to_string(), "https://a.test/1".to_string())]);
        assert_eq!(been.after, [("Three".to_string(), "https://a.test/3".to_string())]);
        assert_eq!(been.scroll, Some((0.0, 250.0)));
        assert!(super::read_kept(b"bplist00").is_none(), "WebKit's own kind");
        assert!(super::read_kept(&[super::KEPT, br#"{"pages":[],"now":0}"#].concat()).is_none());
    }

    #[test]
    fn requests_keep_their_kind() {
        assert_eq!((kind(0), kind(1), kind(3), kind(13), kind(6), kind(99)), (Kind::Document, Kind::Frame, Kind::Script, Kind::Xhr, Kind::Other, Kind::Other));
    }

    #[test]
    fn json_becomes_foundation_objects_that_wry_can_write_again() {
        for v in [json!("a \"b\""), json!(3), json!(true), json!([1, { "a": null }])] {
            let o = object(&v).unwrap();
            let again: Retained<AnyObject> = unsafe { msg_send![class!(NSJSONSerialization), dataWithJSONObject: &*o, options: 4usize, error: std::ptr::null_mut::<This>()] };
            let (n, bytes): (usize, *const u8) = unsafe { (msg_send![&*again, length], msg_send![&*again, bytes]) };
            assert_eq!(serde_json::from_slice::<Value>(unsafe { std::slice::from_raw_parts(bytes, n) }).unwrap(), v);
        }
    }
}
