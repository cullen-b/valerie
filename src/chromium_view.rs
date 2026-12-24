//! A page that Chromium shows. It's a WebKit view that never loads anything itself: a subclass of wry's, with Chromium's
//! view inside it, that answers what Valerie asks a page (its address, scripts, pictures, history) from Chromium. The
//! rest of Valerie keeps treating it as any other page. What talks to Chromium itself is in chromium/ (a library with a
//! few C functions that take JSON); it's loaded when the first such page opens.
use crate::app::{Source, Target, UserEvent};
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
    /// The size of a window of its own. None: Valerie opened it as a tab, or blocked it.
    pub popup: Rc<dyn Fn(&str, Option<(f64, f64)>, bool) -> Option<(f64, f64)>>,
    pub permission: std::sync::Arc<dyn Fn(wry::PermissionKind) -> wry::PermissionResponse + Send + Sync>,
    pub download: Rc<dyn Fn(String, &mut std::path::PathBuf) -> bool>,
    pub downloaded: Rc<dyn Fn(String, Option<std::path::PathBuf>, bool)>,
    /// The site's login from WebKit, put in place before the page loads.
    pub cookies: Vec<Value>,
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
    /// An empty page shows first, while a login is brought along: what it says about itself isn't passed on.
    blank_first: Cell<bool>,
    /// The site that was last given a name and password, until a page loads: asking again means they were wrong.
    signed_in: RefCell<String>,
}

thread_local! {
    static PAGES: RefCell<HashMap<u64, Rc<Page>>> = RefCell::new(HashMap::new());
    /// The handlers of the view that's being built right now.
    static NEXT: RefCell<Option<Handlers>> = const { RefCell::new(None) };
    static CALLS: Cell<i64> = const { Cell::new(1) };
    static IDS: Cell<u64> = const { Cell::new(1) };
    /// Pop-up windows, and the page each belongs to.
    static POPUPS: RefCell<HashMap<u64, u64>> = RefCell::new(HashMap::new());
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
pub fn start() -> bool {
    LIBRARY
        .get_or_init(|| {
            let began = std::time::Instant::now();
            match unsafe { load() } {
                Ok(l) => {
                    crate::log::line("chromium", format!("started in {} ms", began.elapsed().as_millis()));
                    // Reading the ad filters takes a moment, and pages ask for them as they load.
                    std::thread::spawn(|| {
                        crate::blocking::page_script("https://example.com/", true);
                        FILTERS_READ.store(true, Relaxed);
                    });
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

unsafe fn load() -> Result<Library, String> {
    let (version, app) = crate::chromium::installed().ok_or("it isn't installed")?;
    let path = CString::new(app.join("Contents/Frameworks/libvalerie_chromium.dylib").to_string_lossy().as_bytes()).map_err(|e| e.to_string())?;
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
    let config = json!({
        "app": app, "data": data, "keychain": if released { "Valerie Chromium Safe Storage" } else { "" }, "locale": "en-US",
        "log": crate::config::data_dir().join("logs/chromium.log"), "switches": ["autoplay-policy=no-user-gesture-required"], // as in WebKit; content.js holds back tabs out of sight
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
    page(POPUPS.with_borrow(|p| p.get(&id).copied()).unwrap_or(id))
}

unsafe fn parse(text: *const c_char) -> Value {
    if text.is_null() { Value::Null } else { serde_json::from_slice(CStr::from_ptr(text).to_bytes()).unwrap_or_default() }
}

extern "C" fn event(id: u64, text: *const c_char) {
    let v = unsafe { parse(text) };
    let at = |k: &str| v[k].as_str().unwrap_or_default().to_string();
    let yes = |k: &str| v[k].as_bool().unwrap_or(false);
    let what = at("on");
    if let Some(opener) = POPUPS.with_borrow(|p| p.get(&id).copied()) {
        match what.as_str() {
            "closed" => drop(POPUPS.with_borrow_mut(|p| p.remove(&id))),
            "permission" | "sign_in" | "certificate" => tell(id, json!({ "do": "answer", "id": v["id"], "yes": false })),
            "dialog" => dialog(id, std::ptr::null_mut(), &v),
            "open_tab" => {
                if let Some(p) = page(opener) {
                    (p.on.send)(UserEvent::NewWindow { target: p.on.target, url: at("url") });
                }
            }
            "copy" => copy_text(&at("text")),
            _ => {}
        }
        return;
    }
    // A download can end after its tab closed: any page will do to tell Valerie.
    if what == "downloaded" {
        if let Some(p) = page(id).or_else(|| PAGES.with_borrow(|p| p.values().next().cloned())) {
            (p.on.downloaded)(at("url"), Some(at("path").into()), yes("ok"));
        }
        return;
    }
    let Some(p) = page(id) else { return };
    let delegate: *mut AnyObject = unsafe { msg_send![p.view, navigationDelegate] };
    let nothing = nothing();
    if p.blank_first.get() && matches!(what.as_str(), "start" | "end" | "address" | "title") {
        if what != "start" || at("url") == "about:blank" {
            return;
        }
        p.blank_first.set(false);
        say(&p, "Page.resetNavigationHistory", json!({}));
    }
    match what.as_str() {
        "ipc" => (p.on.send)(UserEvent::Ipc { from: Source::Page(p.on.target), msg: at("msg") }),
        "state" => {
            p.loading.set(yes("loading"));
            p.back.set(yes("back"));
            p.forward.set(yes("forward"));
        }
        // wry's own delegate hears about each page, so what Valerie hooked up there runs for these too.
        "start" => {
            p.url.replace(at("url"));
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
            if !delegate.is_null() {
                let _: () = unsafe { msg_send![delegate, webView: p.view, didFinishNavigation: &*nothing] };
            }
            report_blocked(&p, delegate);
            add_filters(&p, &at("url"), true, true);
            learn_history(&p);
        }
        "address" => {
            p.url.replace(at("url"));
            learn_history(&p);
        }
        // -3: stopped on purpose (a download, another page asked for).
        "error" if v["code"] == -3 => {}
        "error" => crate::log::line("page", format!("{} didn't load in Chromium ({}): {}", crate::filters::host_of(&at("url")), v["code"], at("text"))),
        "title" => unsafe {
            let key = NSString::from_str("title");
            let _: () = msg_send![p.view, willChangeValueForKey: &*key];
            p.title.replace(at("title"));
            let _: () = msg_send![p.view, didChangeValueForKey: &*key];
        },
        "cdp" => {
            let reply = v["req"].as_i64().and_then(|n| p.waiting.borrow_mut().remove(&n));
            if let Some(done) = reply {
                done(if yes("ok") { Ok(v["result"].clone()) } else { Err(v["result"]["message"].as_str().unwrap_or("it failed").to_string()) });
            }
        }
        "popup" => {
            if let Some(popup) = v["popup"].as_u64() {
                POPUPS.with_borrow_mut(|m| m.insert(popup, id));
            }
        }
        "open_tab" => (p.on.send)(UserEvent::NewWindow { target: p.on.target, url: at("url") }),
        "copy" => copy_text(&at("text")),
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
        "certificate" => {
            let question = v["id"].clone();
            let answer = move |n: Option<usize>| tell(id, json!({ "do": "answer", "id": question, "yes": n.is_some(), "pick": n }));
            if !crate::platform::CLIENT_CERTIFICATES.load(std::sync::atomic::Ordering::Relaxed) {
                return answer(None);
            }
            let names: Vec<String> = v["names"].as_array().into_iter().flatten().map(|n| n.as_str().unwrap_or("Certificate").to_string()).collect();
            unsafe { crate::client_certs::choose(p.view, &at("host"), names, answer) }
        }
        "crashed" => {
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
            let go = (p.on.navigate)(url.clone());
            if go && id == p.id {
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

/// The scripts that hide ads on a site, in place before its page starts. Frames of other sites run in processes of their
/// own, which these don't reach.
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
        let entries = r["entries"].as_array().into_iter().flatten().map(|e| (e["id"].as_i64().unwrap_or(-1), text(&e["title"]), text(&e["url"]))).collect();
        page.history.replace((entries, r["currentIndex"].as_u64().unwrap_or(0) as usize));
    });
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

fn dialog(id: u64, view: *mut AnyObject, v: &Value) {
    let host = crate::filters::host_of(v["origin"].as_str().unwrap_or_default()).trim_start_matches("www.").to_string();
    let title = if host.is_empty() { "This page says".to_string() } else { format!("{host} says") };
    let text = v["text"].as_str().unwrap_or_default();
    let question = v["id"].clone();
    let answer = move |button: usize, typed: Option<String>| tell(id, json!({ "do": "answer", "id": question, "yes": button == 0, "text": typed.unwrap_or_default() }));
    match v["kind"].as_str().unwrap_or_default() {
        "alert" => crate::platform::page_sheet(view, &title, text, &["OK"], None, answer),
        "prompt" => crate::platform::page_sheet(view, &title, text, &["OK", "Cancel"], Some(v["default"].as_str().unwrap_or_default()), answer),
        "leave" => crate::platform::page_sheet(view, "Leave this page?", "What you typed or changed here may be lost.", &["Leave", "Stay"], None, answer),
        _ => crate::platform::page_sheet(view, &title, text, &["OK", "Cancel"], None, answer),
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
            (p.on.send)(UserEvent::PageFullscreen);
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

/// Whether Chromium shows this view's page.
pub fn shows(wv: &wry::WebView) -> bool {
    use wry::WebViewExtMacOS;
    running() && of(Retained::as_ptr(&wv.webview()) as *mut AnyObject).is_some()
}

/// Where a mouse event for a page goes: Chromium's own view inside it, or the page's view when WebKit shows it.
pub fn event_view(view: *mut AnyObject) -> *mut AnyObject {
    if !running() || of(view).is_none() {
        return view;
    }
    let mut at = view;
    unsafe {
        loop {
            let inside: *mut AnyObject = msg_send![at, subviews];
            let next: *mut AnyObject = msg_send![inside, lastObject];
            if next.is_null() {
                return at;
            }
            at = next;
            if (*at).class().name().to_bytes().starts_with(b"RenderWidgetHostView") {
                return at;
            }
        }
    }
}

fn text(s: *mut AnyObject) -> String {
    if s.is_null() { String::new() } else { unsafe { (*(s as *mut NSString)).to_string() } }
}

type This = *mut AnyObject;

/// A view's page is made with its first load, which wry asks for while it builds the view.
fn first_load(view: This) -> Option<Rc<Page>> {
    let on = NEXT.take()?;
    let id = IDS.with(|n| n.replace(n.get() + 1));
    let page = Rc::new(Page {
        id, view, on, open: Cell::new(false), url: RefCell::default(), title: RefCell::default(), loading: Cell::new(true), back: Cell::new(false), forward: Cell::new(false),
        zoom: Cell::new(1.0), dark: Cell::new(false), devtools: Cell::new(false), camera: Cell::new(false), microphone: Cell::new(false), full: RefCell::new(None), waiting: RefCell::default(),
        history: RefCell::default(), filters: RefCell::default(), first_host: RefCell::default(), blank_first: Cell::new(false), signed_in: RefCell::default(),
    });
    PAGES.with_borrow_mut(|p| p.insert(id, page.clone()));
    Some(page)
}

/// wry lets go of the view: the page goes with it.
extern "C-unwind" fn close(this: This, _: Sel) {
    if let Some(p) = of(this) {
        PAGES.with_borrow_mut(|m| m.remove(&p.id));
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
    let mut scripts = scripts(p.view);
    // The first page is on its way before Chromium takes any calls, so its filters go in with Valerie's own scripts. They
    // check the site themselves, and do nothing on the ones that come after.
    if FILTERS_READ.load(Relaxed) && crate::blocking::on_for(url) {
        p.first_host.replace(crate::filters::host_of(url).to_ascii_lowercase());
        scripts.extend(crate::blocking::page_script(url, true).map(|s| (s, false)));
    }
    p.blank_first.set(!cookies.is_empty());
    let config = json!({
        "url": if cookies.is_empty() { url } else { "about:blank" }, "headers": headers, "width": size.size.width.max(1.0) as i64, "height": size.size.height.max(1.0) as i64,
        "profile": profile, "scripts": scripts,
    });
    if let (Some(l), Ok(config)) = (library(), CString::new(config.to_string())) {
        unsafe { (l.open)(p.id, p.view as *mut c_void, config.as_ptr()) };
    }
    say(p, "Page.enable", json!({}));
    if let Some(agent) = &p.on.user_agent {
        say(p, "Emulation.setUserAgentOverride", json!({ "userAgent": agent }));
    }
    if p.dark.get() {
        prefer_dark(p);
    }
    if !cookies.is_empty() {
        let (id, load) = (p.id, json!({ "do": "load", "url": url, "headers": headers }));
        put_cookies(p, cookies, move |n| {
            crate::log::line("chromium", format!("brought {n} cookies along from WebKit"));
            tell(id, load);
        });
    }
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
        if let (0, Some(d)) = (left.get(), done.take()) {
            d(taken.get());
        }
    });
    for c in cookies {
        let heard = heard.clone();
        call(p, "Network.setCookie", c, move |r| heard(r.is_ok_and(|r| r["success"] != false)));
    }
}

/// The scripts Valerie gave the view for each page, as [source, only the page itself]. wry's own first one is left out: it
/// makes `window.ipc` out of WebKit's messages, and Chromium's side has its own.
fn scripts(view: *mut AnyObject) -> Vec<(String, bool)> {
    unsafe {
        let config: This = msg_send![view, configuration];
        let controller: This = msg_send![config, userContentController];
        let all: This = msg_send![controller, userScripts];
        let n: usize = msg_send![all, count];
        (0..n)
            .map(|i| {
                let s: This = msg_send![all, objectAtIndex: i];
                (text(msg_send![s, source]), msg_send![s, isForMainFrameOnly])
            })
            .filter(|(source, _)| !source.starts_with("Object.defineProperty(window, 'ipc'"))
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
        if let Target::Tab(tab) = p.on.target {
            return (p.on.send)(UserEvent::Chromium(crate::app::chromium_ui::Event::Rebuild(tab)));
        }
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

extern "C-unwind" fn go_back(this: This, _: Sel) -> This {
    order(this, json!({ "do": "back" }));
    std::ptr::null_mut()
}

extern "C-unwind" fn go_forward(this: This, _: Sel) -> This {
    order(this, json!({ "do": "forward" }));
    std::ptr::null_mut()
}

extern "C-unwind" fn can_go_back(this: This, _: Sel) -> Bool {
    of(this).is_some_and(|p| p.back.get()).into()
}

extern "C-unwind" fn can_go_forward(this: This, _: Sel) -> Bool {
    of(this).is_some_and(|p| p.forward.get()).into()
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
                done.call((null, Retained::as_ptr(&error(4, &why)) as This));
            }
            Ok(r) => match r["result"].get("value").filter(|v| !v.is_null()).and_then(object) {
                Some(value) => done.call((Retained::as_ptr(&value) as This, null)),
                None => done.call((null, null)),
            },
            Err(why) => done.call((null, Retained::as_ptr(&error(2, &why)) as This)),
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
    call(&p, "Page.captureScreenshot", json!({ "format": "png", "optimizeForSpeed": true }), move |r| {
        let image = data(r).and_then(|png| unsafe {
            let image: This = msg_send![class!(NSImage), alloc];
            let image: This = msg_send![image, initWithData: &*png];
            let image = Retained::from_raw(image).ok_or("the picture couldn't be read")?;
            if wide <= 0.0 || view.size.width <= 0.0 {
                return Ok(image);
            }
            // Drawn at the width that was asked for, like WebKit's.
            let size = NSSize::new(wide, (view.size.height * wide / view.size.width).round());
            let small: This = msg_send![class!(NSImage), alloc];
            let small: This = msg_send![small, initWithSize: size];
            let small = Retained::from_raw(small).ok_or("no room for the picture")?;
            let _: () = msg_send![&*small, lockFocus];
            let zero = NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(0.0, 0.0));
            let _: () = msg_send![&*image, drawInRect: NSRect::new(NSPoint::new(0.0, 0.0), size), fromRect: zero, operation: 2usize, fraction: 1.0f64];
            let _: () = msg_send![&*small, unlockFocus];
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
        let h = p.history.borrow();
        h.0.get(h.1.checked_add_signed(steps)?).cloned()
    });
    let Some((entry, title, url)) = found else { return std::ptr::null_mut() };
    // A dictionary answers `URL` and `title` only through a class of its own.
    let class = class_with(c"ValerieChromiumHistoryItem", class!(NSObject), |c| unsafe {
        c.add_ivar::<Cell<i64>>(c"entry");
        c.add_ivar::<Cell<*mut AnyObject>>(c"url");
        c.add_ivar::<Cell<*mut AnyObject>>(c"name");
        c.add_method(sel!(URL), item_url as extern "C-unwind" fn(_, _) -> _);
        c.add_method(sel!(title), item_title as extern "C-unwind" fn(_, _) -> _);
    });
    let item = new(class);
    unsafe {
        let set = |name: &CStr, value: This| class.instance_variable(name).expect("added above").load::<Cell<*mut AnyObject>>(&item).set(value);
        class.instance_variable(c"entry").expect("added above").load::<Cell<i64>>(&item).set(entry);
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
        let entry = unsafe { (*item).class().instance_variable(c"entry").map(|i| i.load::<Cell<i64>>(&*item).get()) };
        say(&p, "Page.navigateToHistoryEntry", json!({ "entryId": entry }));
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
        let inner = event_view(this);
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

/// Cookies from WebKit's jar for a site, the way Chromium takes them. `done` hears them.
pub fn webkit_cookies(wv: &wry::WebView, url: &str, done: impl FnOnce(Vec<Value>) + 'static) {
    use wry::WebViewExtMacOS;
    let site = crate::filters::base_domain(&crate::filters::host_of(url).to_ascii_lowercase()).to_string();
    let done = Cell::new(Some(done));
    let got = RcBlock::new(move |all: *mut AnyObject| {
        let Some(done) = done.take() else { return };
        let n: usize = unsafe { msg_send![all, count] };
        done((0..n).filter_map(|i| unsafe { cookie(msg_send![all, objectAtIndex: i], &site) }).collect());
    });
    unsafe {
        let config: This = msg_send![&*wv.webview(), configuration];
        let store: This = msg_send![config, websiteDataStore];
        let jar: This = msg_send![store, httpCookieStore];
        let _: () = msg_send![jar, getAllCookies: &*got];
    }
}

unsafe fn cookie(c: This, site: &str) -> Option<Value> {
    let domain = text(msg_send![c, domain]);
    let host = domain.trim_start_matches('.').to_ascii_lowercase();
    if !crate::filters::site_matches(site, &host) {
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
