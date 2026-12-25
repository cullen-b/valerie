//! One Chromium page: its CEF handlers, what it reports to Valerie, and what Valerie can ask of it.
use crate::{blocked, decide, devtools, event, full, menu};
use cef::*;
use objc2::rc::Retained;
use objc2::runtime::AnyObject;
use objc2::msg_send;
use objc2_foundation::NSRect;
use serde_json::{json, Value};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::ffi::c_void;
use std::sync::{Arc, Mutex};

/// Ids of windows a site opened itself (sign-in pop-ups); Valerie's own ids stay far below.
const FIRST_POPUP: u64 = 1 << 40;

pub(crate) struct View {
    pub(crate) browser: Option<Browser>,
    /// Kept until Chromium has really closed the page, whatever Valerie does with its window in the meantime.
    pub(crate) parent: Option<Retained<AnyObject>>,
    /// In Chromium's full browser (full.rs).
    pub(crate) full: bool,
    /// What was asked before the page existed.
    waiting: Vec<Value>,
    closing: bool,
    observer: Option<Registration>,
}

/// A question the page is waiting on, answered by {"do": "answer"}.
enum Question {
    Media(MediaAccessCallback, u32),
    Permission(PermissionPromptCallback),
    Dialog(JsdialogCallback),
    SignIn(AuthCallback),
    Certificate(SelectClientCertificateCallback, Vec<X509Certificate>),
}

/// What request handlers read off the main thread.
#[derive(Default)]
struct Shared {
    page: Mutex<String>,
    /// Extra headers for the next load of exactly this address.
    headers: Mutex<Option<(String, Vec<(String, String)>)>>,
    scripts: Mutex<String>,
}

thread_local! {
    static VIEWS: RefCell<HashMap<u64, View>> = RefCell::new(HashMap::new());
    static CONTEXTS: RefCell<HashMap<String, RequestContext>> = RefCell::new(HashMap::new());
    static QUESTIONS: RefCell<HashMap<u64, (u64, Question)>> = RefCell::new(HashMap::new());
    static DOWNLOADS: RefCell<HashMap<u32, String>> = RefCell::new(HashMap::new());
    static NEXT: Cell<u64> = const { Cell::new(1) };
    static COOKIES: Cell<usize> = const { Cell::new(0) };
    static READY: Cell<bool> = const { Cell::new(false) };
    static EARLY: RefCell<Vec<Box<dyn FnOnce()>>> = RefCell::new(Vec::new());
}

fn next() -> u64 {
    NEXT.with(|n| n.replace(n.get() + 1))
}

pub(crate) fn with<R>(id: u64, f: impl FnOnce(&mut View) -> R) -> Option<R> {
    VIEWS.with(|v| v.borrow_mut().get_mut(&id).map(f))
}

pub(crate) fn browser(id: u64) -> Option<Browser> {
    with(id, |v| v.browser.clone()).flatten()
}

/// Tell Valerie, unless it already let go of this view.
fn emit(id: u64, v: Value) {
    if with(id, |v| !v.closing).unwrap_or(false) {
        event(id, v);
    }
}

fn s(v: Option<&CefString>) -> String {
    v.map(CefString::to_string).unwrap_or_default()
}

fn own(v: CefStringUserfree) -> String {
    CefString::from(&v).to_string()
}

/// Whether this is the page that the view was made for. In the full browser its client also hears of tabs that an extension
/// adds beside it.
fn own_page(id: u64, b: &Option<&mut Browser>) -> bool {
    let now = b.as_ref().map(|b| b.identifier());
    with(id, |v| v.browser.as_ref().is_none_or(|own| Some(own.identifier()) == now)).unwrap_or(true)
}

fn main_frame(f: &Option<&mut Frame>) -> bool {
    f.as_ref().is_some_and(|f| f.is_main() != 0)
}

/// Chromium can open pages now.
pub fn ready() {
    READY.with(|r| r.set(true));
    for f in EARLY.with(|e| std::mem::take(&mut *e.borrow_mut())) {
        f();
    }
}

fn context(profile: &str) -> Option<RequestContext> {
    if let Some(c) = CONTEXTS.with(|m| m.borrow().get(profile).cloned()) {
        return Some(c);
    }
    let root = crate::DATA.get()?;
    if full::on() && crate::MAIN.get().is_some_and(|m| m == profile) {
        return request_context_get_global_context(); // Chromium starts the extensions in this one as well, so it may as well be of use
    }
    let settings = RequestContextSettings {
        // Empty = in memory only, for private windows: each has its own and takes it along when it closes.
        cache_path: if profile.is_empty() { "".into() } else { format!("{root}/{profile}").as_str().into() },
        persist_session_cookies: 1,
        ..Default::default()
    };
    let c = request_context_create_context(Some(&settings), None)?;
    if !profile.is_empty() {
        CONTEXTS.with(|m| m.borrow_mut().insert(profile.to_string(), c.clone()));
    }
    Some(c)
}

pub fn open(id: u64, parent: *mut c_void, config: Value) {
    // Extensions stay out of private windows, so those can do without the full browser.
    let full = full::on() && config["profile"].as_str().is_some_and(|p| !p.is_empty());
    let parent = unsafe { Retained::retain(parent as *mut AnyObject) };
    VIEWS.with(|v| v.borrow_mut().insert(id, View { browser: None, parent, full, waiting: Vec::new(), closing: false, observer: None }));
    let create = move || create(id, config);
    if READY.with(Cell::get) {
        create();
    } else {
        EARLY.with(|e| e.borrow_mut().push(Box::new(create)));
    }
}

wrap_task! {
    struct Create { id: u64, config: Value }
    impl Task { fn execute(&self) { create(self.id, self.config.clone()) } }
}

fn create(id: u64, config: Value) {
    let Some(Some((parent, in_full))) = with(id, |v| if v.closing { None } else { v.parent.clone().map(|p| (p, v.full)) }) else {
        VIEWS.with(|v| v.borrow_mut().remove(&id));
        return;
    };
    let profile = config["profile"].as_str().unwrap_or_default().to_string();
    let mut context = context(&profile);
    if in_full && !full::settled(&profile, context.as_ref()) {
        post_delayed_task(ThreadId::UI, Some(&mut Create::new(id, config)), 5);
        return;
    }
    let shared = Arc::new(Shared::default());
    let url = config["url"].as_str().unwrap_or("about:blank").to_string();
    *shared.scripts.lock().unwrap() = config["scripts"].to_string();
    *shared.page.lock().unwrap() = url.clone();
    set_headers(&shared, &url, &config["headers"]);
    SHARED.with(|m| m.borrow_mut().insert(id, shared.clone()));
    let bounds = Rect { x: 0, y: 0, width: config["width"].as_i64().unwrap_or(800) as i32, height: config["height"].as_i64().unwrap_or(600) as i32 };
    let window = if in_full { full::window(&bounds) } else { WindowInfo { runtime_style: RuntimeStyle::ALLOY, ..Default::default() }.set_as_child(Retained::as_ptr(&parent) as *mut c_void, &bounds) };
    let mut client = Page::new(id, shared.clone());
    let mut extra = page_scripts(&shared);
    let settings = BrowserSettings::default();
    let ok = browser_host_create_browser(Some(&window), Some(&mut client), Some(&url.as_str().into()), Some(&settings), extra.as_mut(), context.as_mut());
    if ok != 1 {
        if in_full {
            full::made();
        }
        failed(id);
    }
}

pub(crate) fn failed(id: u64) {
    with(id, |v| v.parent = None); // nothing will be made in it
    emit(id, json!({ "on": "failed" }));
}

pub(crate) fn tell_valerie(id: u64, v: Value) {
    emit(id, v);
}

thread_local!(static SHARED: RefCell<HashMap<u64, Arc<Shared>>> = RefCell::new(HashMap::new()));

fn page_scripts(shared: &Shared) -> Option<DictionaryValue> {
    let d = dictionary_value_create()?;
    d.set_string(Some(&"scripts".into()), Some(&shared.scripts.lock().unwrap().as_str().into()));
    Some(d)
}

fn set_headers(shared: &Shared, url: &str, headers: &Value) {
    let list: Vec<(String, String)> = headers.as_array().into_iter().flatten().filter_map(|h| Some((h[0].as_str()?.to_string(), h[1].as_str()?.to_string()))).collect();
    *shared.headers.lock().unwrap() = (!list.is_empty()).then(|| (url.to_string(), list));
}

pub fn send(id: u64, command: Value) {
    if command["do"] == "answer" {
        return answer(command);
    }
    let Some(b) = browser(id) else {
        with(id, |v| v.waiting.push(command));
        return;
    };
    run(id, &b, command);
}

fn run(id: u64, b: &Browser, c: Value) {
    let Some(host) = b.host() else { return };
    let text = |k: &str| c[k].as_str().unwrap_or_default();
    let on = |k: &str| c[k].as_bool().unwrap_or(false);
    match text("do") {
        "load" => {
            if let Some(shared) = SHARED.with(|m| m.borrow().get(&id).cloned()) {
                set_headers(&shared, text("url"), &c["headers"]);
            }
            if let Some(f) = b.main_frame() {
                f.load_url(Some(&text("url").into()));
            }
        }
        "reload" if on("hard") => b.reload_ignore_cache(),
        "reload" => b.reload(),
        "stop" => b.stop_load(),
        "back" => b.go_back(),
        "forward" => b.go_forward(),
        // Chromium's zoom is a level: each step is 1.2 times the one before.
        "zoom" => host.set_zoom_level(c["factor"].as_f64().unwrap_or(1.0).max(0.1).ln() / 1.2f64.ln()),
        "run" => {
            if let Some(f) = b.main_frame() {
                f.execute_java_script(Some(&text("js").into()), None, 0);
            }
        }
        // Asked in the page's own process, so a page that is leaving can still answer (page.rs). `frame`: a frame in it.
        "ask" => {
            let asked = if c["frame"].is_string() { b.frame_by_identifier(Some(&text("frame").into())) } else { b.main_frame() };
            if asked.is_none() {
                let gone = json!({ "on": "answer", "msg": json!({ "req": c["req"], "value": null }).to_string() });
                post_task(ThreadId::UI, Some(&mut EmitLater::new(id, gone)));
            }
            let question = asked.zip(process_message_create(Some(&"ask".into())));
            if let Some((f, mut m)) = question {
                if let Some(args) = m.argument_list() {
                    args.set_int(0, c["req"].as_i64().unwrap_or_default() as i32);
                    args.set_string(1, Some(&text("js").into()));
                }
                f.send_process_message(ProcessId::RENDERER, Some(&mut m));
            }
        }
        // The frames in the page, also those that other processes show. The answer comes as an event of the same name.
        "frames" => {
            let mut names = CefStringList::new();
            b.frame_identifiers(Some(&mut names));
            let inside = names.into_iter().filter_map(|name| {
                let f = b.frame_by_identifier(Some(&name.as_str().into())).filter(|f| f.is_main() == 0)?;
                Some(json!({ "name": name, "url": own(f.url()) }))
            });
            let told = json!({ "on": "frames", "req": c["req"], "frames": inside.collect::<Vec<_>>() });
            post_task(ThreadId::UI, Some(&mut EmitLater::new(id, told)));
        }
        // The answer comes as an event of the same name.
        "process" => {
            if let Some((f, mut m)) = b.main_frame().zip(process_message_create(Some(&"process".into()))) {
                f.send_process_message(ProcessId::RENDERER, Some(&mut m));
            }
        }
        // One DevTools protocol call; its result comes back as an event with the same number.
        "cdp" if c["method"] == "Page.printToPDF" && with(id, |v| v.full) == Some(true) => print_to_pdf(id, &host, &c),
        "cdp" => {
            let message = json!({ "id": c["req"], "method": c["method"], "params": c["params"] }).to_string();
            if host.send_dev_tools_message(Some(message.as_bytes())) != 1 {
                emit(id, json!({ "on": "cdp", "req": c["req"], "ok": false, "result": { "message": "Chromium didn't take the call" } }));
            }
        }
        "focus" => {
            if with(id, |v| v.full) == Some(true) {
                full::front(id, b, on("on"));
            }
            host.set_focus(on("on") as i32)
        }
        "extension" => full::press(id, b, text("extension"), c["x"].as_f64().unwrap_or_default(), c["y"].as_f64().unwrap_or_default()),
        "devtools" if on("open") => {
            let at = c["x"].as_i64().zip(c["y"].as_i64()).map(|(x, y)| Point { x: x as i32, y: y as i32 });
            devtools::open(id, &host, at);
        }
        "devtools" => host.close_dev_tools(),
        "find" => host.find(Some(&text("text").into()), on("forward") as i32, on("match_case") as i32, on("next") as i32),
        "find_stop" => host.stop_finding(on("clear") as i32),
        "print" => host.print(),
        "mute" => host.set_audio_muted(on("on") as i32),
        "download" => host.start_download(Some(&text("url").into())),
        "leave_fullscreen" => host.exit_fullscreen(1),
        "front" => {
            let at = with(id, |v| v.parent.clone().filter(|_| v.full)).flatten();
            let at = at.map(|p| Retained::as_ptr(&p).cast_mut()).unwrap_or(host.window_handle() as *mut AnyObject);
            let w: *mut AnyObject = unsafe { msg_send![at, window] };
            if !w.is_null() {
                let _: () = unsafe { msg_send![w, makeKeyAndOrderFront: std::ptr::null::<AnyObject>()] };
            }
        }
        _ => {}
    }
}

fn answer(c: Value) {
    let Some((_, q)) = c["id"].as_u64().and_then(|id| QUESTIONS.with(|m| m.borrow_mut().remove(&id))) else { return };
    let (yes, text) = (c["yes"].as_bool().unwrap_or(false), c["text"].as_str().unwrap_or_default());
    match q {
        Question::Media(cb, asked) => cb.cont(if yes { asked } else { 0 }),
        Question::Permission(cb) => cb.cont(if yes { PermissionRequestResult::ACCEPT } else { PermissionRequestResult::DENY }),
        Question::Dialog(cb) => cb.cont(yes as i32, Some(&text.into())),
        Question::SignIn(cb) if yes => cb.cont(Some(&c["name"].as_str().unwrap_or_default().into()), Some(&text.into())),
        Question::SignIn(cb) => cb.cancel(),
        // Nothing = go on without one.
        Question::Certificate(cb, mut all) => cb.select(c["pick"].as_u64().filter(|_| yes).and_then(|n| all.get_mut(n as usize))),
    }
}

/// Ask Valerie; its answer comes as {"do": "answer", "id": …}. False when the view is gone (nothing will answer).
fn ask(view: u64, q: Question, mut v: Value) {
    let id = next();
    QUESTIONS.with(|m| m.borrow_mut().insert(id, (view, q)));
    v["id"] = json!(id);
    if with(view, |v| v.closing).unwrap_or(true) {
        return answer(json!({ "id": id }));
    }
    event(view, v);
}

pub fn close(id: u64) {
    let b = with(id, |v| {
        v.closing = true;
        v.browser.clone()
    });
    // Whatever it was still asking counts as "no".
    let open: Vec<u64> = QUESTIONS.with(|m| m.borrow().iter().filter(|(_, (v, _))| *v == id).map(|(q, _)| *q).collect());
    for q in open {
        answer(json!({ "id": q }));
    }
    if let Some(host) = b.flatten().and_then(|b| b.host()) {
        host.close_browser(1);
    }
}

pub fn close_all() {
    full::close_strays();
    for id in VIEWS.with(|v| v.borrow().keys().copied().collect::<Vec<_>>()) {
        close(id);
    }
}

/// Writes cookies to the disk now: the full browser would lose the last half minute's when it ends.
pub fn write_cookies() -> usize {
    let mut all: Vec<RequestContext> = CONTEXTS.with(|m| m.borrow().values().cloned().collect());
    all.extend(request_context_get_global_context());
    COOKIES.set(0);
    let asked = all.iter().filter_map(|c| c.cookie_manager(None)).filter(|m| m.flush_store(Some(&mut Written::new())) != 0).count();
    drop(all);
    asked
}

pub fn cookies_written() -> usize {
    COOKIES.get()
}

wrap_completion_callback! {
    struct Written;
    impl CompletionCallback {
        fn on_complete(&self) {
            COOKIES.set(COOKIES.get() + 1);
        }
    }
}

/// Lets go of everything that belongs to Chromium, for when it ends.
pub fn forget_everything() {
    full::forget();
    QUESTIONS.with(|m| m.borrow_mut().clear());
    CONTEXTS.with(|m| m.borrow_mut().clear());
    let _ = VIEWS.with(|m| std::mem::take(&mut *m.borrow_mut()));
    SHARED.with(|m| m.borrow_mut().clear());
}

/// Pages that are open, and those that Chromium was asked for and is still making: it puts them in a view that has to be there.
pub fn open_count() -> usize {
    VIEWS.with(|v| v.borrow().values().filter(|v| v.browser.is_some() || v.parent.is_some()).count()) + full::strays()
}

wrap_client! {
    struct Page {
        id: u64,
        shared: Arc<Shared>,
    }

    impl Client {
        fn life_span_handler(&self) -> Option<LifeSpanHandler> { Some(Life::new(self.id, self.shared.clone())) }
        fn load_handler(&self) -> Option<LoadHandler> { Some(Load::new(self.id, self.shared.clone())) }
        fn display_handler(&self) -> Option<DisplayHandler> { Some(Display::new(self.id, self.shared.clone())) }
        fn request_handler(&self) -> Option<RequestHandler> { Some(Requests::new(self.id, self.shared.clone())) }
        fn focus_handler(&self) -> Option<FocusHandler> { Some(Focus::new(self.id)) }
        fn permission_handler(&self) -> Option<PermissionHandler> { Some(Permissions::new(self.id)) }
        fn download_handler(&self) -> Option<DownloadHandler> { Some(Downloads::new(self.id)) }
        fn find_handler(&self) -> Option<FindHandler> { Some(Find::new(self.id)) }
        fn jsdialog_handler(&self) -> Option<JsdialogHandler> { Some(Dialogs::new(self.id)) }
        fn context_menu_handler(&self) -> Option<ContextMenuHandler> { Some(Menu::new(self.id)) }

        fn on_process_message_received(&self, _browser: Option<&mut Browser>, frame: Option<&mut Frame>, _source_process: ProcessId, message: Option<&mut ProcessMessage>) -> i32 {
            let (Some(frame), Some(message)) = (frame, message) else { return 0 };
            let (text, origin) = message.argument_list().map(|a| (own(a.string(0)), own(a.string(1)))).unwrap_or_default();
            emit(self.id, json!({ "on": own(message.name()), "msg": text, "url": own(frame.url()), "main": frame.is_main() != 0, "frame": own(frame.identifier()), "origin": origin }));
            1
        }
    }
}

wrap_dev_tools_message_observer! {
    struct Protocol {
        id: u64,
    }

    impl DevToolsMessageObserver {
        fn on_dev_tools_method_result(&self, _browser: Option<&mut Browser>, message_id: i32, success: i32, result: Option<&[u8]>) {
            let result = result.and_then(|r| serde_json::from_slice::<Value>(r).ok()).unwrap_or_default();
            // Later: what Valerie does with it can be another call, and Chromium is still in the middle of this one.
            post_task(ThreadId::UI, Some(&mut EmitLater::new(self.id, json!({ "on": "cdp", "req": message_id, "ok": success == 1, "result": result }))));
        }

        fn on_dev_tools_event(&self, _browser: Option<&mut Browser>, method: Option<&CefString>, params: Option<&[u8]>) {
            let params = params.and_then(|r| serde_json::from_slice::<Value>(r).ok()).unwrap_or_default();
            emit(self.id, json!({ "on": "cdp_event", "method": s(method), "params": params }));
        }
    }
}

/// The full browser has no DevTools call for this. It writes to a file instead, and the answer looks the same.
fn print_to_pdf(id: u64, host: &BrowserHost, c: &Value) {
    let p = &c["params"];
    let number = |k: &str| p[k].as_f64().unwrap_or_default();
    let settings = PdfPrintSettings {
        print_background: (p["printBackground"] == true) as i32,
        paper_width: number("paperWidth"),
        paper_height: number("paperHeight"),
        margin_type: PdfPrintMarginType::CUSTOM,
        ..Default::default()
    };
    let path = std::env::temp_dir().join(format!("valerie-page-{}-{}.pdf", std::process::id(), next()));
    host.print_to_pdf(Some(&path.to_string_lossy().as_ref().into()), Some(&settings), Some(&mut Printed::new(id, c["req"].as_i64().unwrap_or_default())));
}

wrap_pdf_print_callback! {
    struct Printed {
        id: u64,
        request: i64,
    }

    impl PdfPrintCallback {
        fn on_pdf_print_finished(&self, path: Option<&CefString>, ok: i32) {
            let path = s(path);
            let file = std::fs::read(&path);
            let _ = std::fs::remove_file(&path);
            let result = match file {
                Ok(f) if ok != 0 => json!({ "data": base64(&f) }),
                _ => json!({ "message": "Chromium couldn't print the page" }),
            };
            let ok = result["data"].is_string();
            post_task(ThreadId::UI, Some(&mut EmitLater::new(self.id, json!({ "on": "cdp", "req": self.request, "ok": ok, "result": result }))));
        }
    }
}

fn base64(bytes: &[u8]) -> String {
    const LETTERS: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for c in bytes.chunks(3) {
        let n = u32::from_be_bytes([0, c[0], *c.get(1).unwrap_or(&0), *c.get(2).unwrap_or(&0)]);
        for i in 0..4 {
            out.push(if i <= c.len() { LETTERS[(n >> (18 - 6 * i)) as usize & 63] as char } else { '=' });
        }
    }
    out
}

wrap_life_span_handler! {
    struct Life {
        id: u64,
        shared: Arc<Shared>,
    }

    impl LifeSpanHandler {
        #[allow(clippy::too_many_arguments)]
        fn on_before_popup(
            &self,
            _browser: Option<&mut Browser>,
            _frame: Option<&mut Frame>,
            _popup_id: i32,
            target_url: Option<&CefString>,
            _target_frame_name: Option<&CefString>,
            target_disposition: WindowOpenDisposition,
            user_gesture: i32,
            popup_features: Option<&PopupFeatures>,
            _window_info: Option<&mut WindowInfo>,
            client: Option<&mut Option<Client>>,
            _settings: Option<&mut BrowserSettings>,
            extra_info: Option<&mut Option<DictionaryValue>>,
            _no_javascript_access: Option<&mut i32>,
        ) -> i32 {
            let size = popup_features.filter(|f| f.width_set != 0 && f.height_set != 0).map(|f| json!([f.width, f.height]));
            let at = popup_features.filter(|f| f.x_set != 0 && f.y_set != 0).map(|f| json!([f.x, f.y]));
            let choice = decide(self.id, json!({ "ask": "popup", "url": s(target_url), "gesture": user_gesture != 0, "size": size, "at": at,
                "window": target_disposition == WindowOpenDisposition::NEW_POPUP }));
            if choice.as_deref() != Some("window") {
                return 1; // Valerie opens it as a tab, or it was blocked
            }
            let id = FIRST_POPUP + next();
            VIEWS.with(|v| v.borrow_mut().insert(id, View { browser: None, parent: None, full: false, waiting: Vec::new(), closing: false, observer: None }));
            let shared = Arc::new(Shared::default());
            *shared.scripts.lock().unwrap() = self.shared.scripts.lock().unwrap().clone();
            SHARED.with(|m| m.borrow_mut().insert(id, shared.clone()));
            if let Some(e) = extra_info {
                *e = page_scripts(&shared);
            }
            if let Some(c) = client {
                *c = Some(Page::new(id, shared));
            }
            emit(self.id, json!({ "on": "popup", "popup": id }));
            0
        }

        fn on_before_dev_tools_popup(
            &self,
            browser: Option<&mut Browser>,
            _window_info: Option<&mut WindowInfo>,
            client: Option<&mut Option<Client>>,
            _settings: Option<&mut BrowserSettings>,
            extra_info: Option<&mut Option<DictionaryValue>>,
            _use_default_window: Option<&mut i32>,
        ) {
            if self.id < FIRST_POPUP && own_page(self.id, &browser) {
                devtools::coming(self.id, client, extra_info);
            }
        }

        fn on_after_created(&self, browser: Option<&mut Browser>) {
            let (Some(b), Some(host)) = (browser.as_ref(), browser.as_ref().and_then(|b| b.host())) else { return };
            if with(self.id, |v| v.browser.is_some()).unwrap_or(true) {
                return full::stray(b);
            }
            let observer = host.add_dev_tools_message_observer(Some(&mut Protocol::new(self.id)));
            let (parent, in_full, waiting, closing) = with(self.id, |v| {
                v.browser = Some((*b).clone());
                v.observer = observer;
                (v.parent.clone(), v.full, std::mem::take(&mut v.waiting), v.closing)
            })
            .unwrap_or_default();
            if in_full {
                full::created(self.id);
            }
            if closing {
                host.close_browser(1);
                return;
            }
            if let Some(parent) = parent.filter(|_| !in_full) {
                let inner = host.window_handle() as *mut AnyObject;
                unsafe {
                    let bounds: NSRect = msg_send![&*parent, bounds];
                    let _: () = msg_send![inner, setFrame: bounds];
                    let _: () = msg_send![inner, setAutoresizingMask: 18usize]; // as wide and high as its parent
                }
            }
            emit(self.id, json!({ "on": "created" }));
            for c in waiting {
                run(self.id, b, c);
            }
        }

        fn do_close(&self, browser: Option<&mut Browser>) -> i32 {
            if self.id >= FIRST_POPUP {
                return 0; // its window is Chromium's own
            }
            if with(self.id, |v| v.full) == Some(true) {
                return 0; // and so is this one, which nobody sees
            }
            // Left to itself, Chromium would close the window around it: Valerie's.
            if let Some(host) = browser.and_then(|b| b.host()) {
                let _: () = unsafe { msg_send![host.window_handle() as *mut AnyObject, removeFromSuperview] };
            }
            1
        }

        fn on_before_close(&self, browser: Option<&mut Browser>) {
            if !own_page(self.id, &browser) {
                return browser.map(|b| full::stray_gone(b)).unwrap_or_default();
            }
            emit(self.id, json!({ "on": "closed" }));
            let gone = VIEWS.with(|v| v.borrow_mut().remove(&self.id));
            SHARED.with(|m| m.borrow_mut().remove(&self.id));
            drop(gone);
        }
    }
}

wrap_load_handler! {
    struct Load {
        id: u64,
        shared: Arc<Shared>,
    }

    impl LoadHandler {
        fn on_loading_state_change(&self, browser: Option<&mut Browser>, is_loading: i32, can_go_back: i32, can_go_forward: i32) {
            if !own_page(self.id, &browser) {
                return;
            }
            emit(self.id, json!({ "on": "state", "loading": is_loading != 0, "back": can_go_back != 0, "forward": can_go_forward != 0 }));
        }

        fn on_load_start(&self, browser: Option<&mut Browser>, frame: Option<&mut Frame>, _transition_type: TransitionType) {
            if !own_page(self.id, &browser) {
                return;
            }
            if let Some(f) = frame.filter(|f| f.is_main() != 0) {
                let url = own(f.url());
                *self.shared.page.lock().unwrap() = url.clone();
                emit(self.id, json!({ "on": "start", "url": url }));
            }
        }

        fn on_load_end(&self, browser: Option<&mut Browser>, frame: Option<&mut Frame>, http_status_code: i32) {
            if !own_page(self.id, &browser) {
                return;
            }
            if let Some(f) = frame.filter(|f| f.is_main() != 0) {
                emit(self.id, json!({ "on": "end", "url": own(f.url()), "status": http_status_code }));
            }
        }

        fn on_load_error(&self, browser: Option<&mut Browser>, frame: Option<&mut Frame>, error_code: Errorcode, error_text: Option<&CefString>, failed_url: Option<&CefString>) {
            if !own_page(self.id, &browser) {
                return;
            }
            if main_frame(&frame) {
                emit(self.id, json!({ "on": "error", "url": s(failed_url), "code": sys::cef_errorcode_t::from(error_code) as i32, "text": s(error_text) }));
            }
        }
    }
}

wrap_display_handler! {
    struct Display {
        id: u64,
        shared: Arc<Shared>,
    }

    impl DisplayHandler {
        fn on_address_change(&self, browser: Option<&mut Browser>, frame: Option<&mut Frame>, url: Option<&CefString>) {
            if !own_page(self.id, &browser) {
                if let Some(b) = browser.filter(|_| main_frame(&frame)) {
                    full::take_over(b, Some(self.id), &s(url));
                }
                return;
            }
            if main_frame(&frame) {
                *self.shared.page.lock().unwrap() = s(url);
                emit(self.id, json!({ "on": "address", "url": s(url) }));
            }
        }

        fn on_title_change(&self, browser: Option<&mut Browser>, title: Option<&CefString>) {
            if !own_page(self.id, &browser) {
                return;
            }
            emit(self.id, json!({ "on": "title", "title": s(title) }));
        }

        /// Taken care of: otherwise each line that a page writes is made ready for the log, and a page that writes without end fills the memory.
        fn on_console_message(&self, _browser: Option<&mut Browser>, _level: LogSeverity, _message: Option<&CefString>, _source: Option<&CefString>, _line: i32) -> i32 {
            1
        }

        fn on_fullscreen_mode_change(&self, browser: Option<&mut Browser>, fullscreen: i32) {
            if !own_page(self.id, &browser) {
                return;
            }
            emit(self.id, json!({ "on": "fullscreen", "full": fullscreen != 0 }));
        }

        fn on_media_access_change(&self, browser: Option<&mut Browser>, has_video_access: i32, has_audio_access: i32) {
            if !own_page(self.id, &browser) {
                return;
            }
            emit(self.id, json!({ "on": "media", "camera": has_video_access != 0, "microphone": has_audio_access != 0 }));
        }
    }
}

wrap_request_handler! {
    struct Requests {
        id: u64,
        shared: Arc<Shared>,
    }

    impl RequestHandler {
        fn on_before_browse(&self, browser: Option<&mut Browser>, frame: Option<&mut Frame>, request: Option<&mut Request>, user_gesture: i32, is_redirect: i32) -> i32 {
            let Some(request) = request else { return 0 };
            if !own_page(self.id, &browser) {
                return browser.is_some_and(|b| main_frame(&frame) && full::take_over(b, Some(self.id), &own(request.url()))) as i32;
            }
            let answer = decide(self.id, json!({ "ask": "navigate", "url": own(request.url()), "main": main_frame(&frame), "gesture": user_gesture != 0, "redirect": is_redirect != 0 }));
            (answer.as_deref() == Some("no")) as i32
        }

        fn on_open_urlfrom_tab(&self, _browser: Option<&mut Browser>, _frame: Option<&mut Frame>, target_url: Option<&CefString>, _target_disposition: WindowOpenDisposition, user_gesture: i32) -> i32 {
            decide(self.id, json!({ "ask": "popup", "url": s(target_url), "gesture": user_gesture != 0, "size": null, "at": null, "window": false }));
            1
        }

        fn resource_request_handler(&self, _browser: Option<&mut Browser>, _frame: Option<&mut Frame>, _request: Option<&mut Request>, _is_navigation: i32, _is_download: i32, _request_initiator: Option<&CefString>, _disable_default_handling: Option<&mut i32>) -> Option<ResourceRequestHandler> {
            Some(Resources::new(self.id, self.shared.clone()))
        }

        fn auth_credentials(&self, _browser: Option<&mut Browser>, _origin_url: Option<&CefString>, _is_proxy: i32, host: Option<&CefString>, port: i32, realm: Option<&CefString>, scheme: Option<&CefString>, callback: Option<&mut AuthCallback>) -> i32 {
            let Some(cb) = callback else { return 0 };
            // This is called off the main thread.
            post_task(ThreadId::UI, Some(&mut AskSignIn::new(self.id, cb.clone(), s(host), port, s(realm), s(scheme))));
            1
        }

        // Left alone, CEF hands the site the first certificate that fits without asking.
        fn on_select_client_certificate(&self, _browser: Option<&mut Browser>, _is_proxy: i32, host: Option<&CefString>, _port: i32, certificates: Option<&[Option<X509Certificate>]>, callback: Option<&mut SelectClientCertificateCallback>) -> i32 {
            let Some(cb) = callback else { return 0 };
            let all: Vec<X509Certificate> = certificates.into_iter().flatten().flatten().cloned().collect();
            let who = |p: Option<X509CertPrincipal>| p.map(|p| own(p.display_name())).unwrap_or_default();
            let names: Vec<String> = all.iter().map(|c| format!("{} (issued by {})", who(c.subject()), who(c.issuer()))).collect();
            ask(self.id, Question::Certificate(cb.clone(), all), json!({ "on": "certificate", "host": s(host), "names": names }));
            1
        }

        // Answered here, or Chrome's own "Page unresponsive" window opens in extension mode. It goes on waiting: Valerie ends
        // the process when the page is left or reloaded.
        fn on_render_process_unresponsive(&self, browser: Option<&mut Browser>, _callback: Option<&mut UnresponsiveProcessCallback>) -> i32 {
            if own_page(self.id, &browser) {
                emit(self.id, json!({ "on": "stuck" }));
            }
            1
        }

        fn on_render_process_terminated(&self, browser: Option<&mut Browser>, _status: TerminationStatus, error_code: i32, error_string: Option<&CefString>) {
            if !own_page(self.id, &browser) {
                return;
            }
            emit(self.id, json!({ "on": "crashed", "code": error_code, "text": s(error_string) }));
        }
    }
}

wrap_task! {
    struct EmitLater {
        id: u64,
        event: Value,
    }

    impl Task {
        fn execute(&self) {
            emit(self.id, self.event.clone());
        }
    }
}

wrap_task! {
    struct AskSignIn {
        id: u64,
        callback: AuthCallback,
        host: String,
        port: i32,
        realm: String,
        scheme: String,
    }

    impl Task {
        fn execute(&self) {
            ask(self.id, Question::SignIn(self.callback.clone()), json!({ "on": "sign_in", "host": self.host, "port": self.port, "realm": self.realm, "scheme": self.scheme }));
        }
    }
}

wrap_resource_request_handler! {
    struct Resources {
        id: u64,
        shared: Arc<Shared>,
    }

    impl ResourceRequestHandler {
        fn on_before_resource_load(&self, _browser: Option<&mut Browser>, _frame: Option<&mut Frame>, request: Option<&mut Request>, _callback: Option<&mut Callback>) -> ReturnValue {
            let Some(request) = request else { return ReturnValue::CONTINUE };
            let url = own(request.url());
            if request.resource_type() == ResourceType::MAIN_FRAME {
                let mut headers = self.shared.headers.lock().unwrap();
                if headers.as_ref().is_some_and(|(u, _)| *u == url) {
                    for (k, v) in headers.take().map(|h| h.1).unwrap_or_default() {
                        request.set_header_by_name(Some(&k.as_str().into()), Some(&v.as_str().into()), 1);
                    }
                }
                return ReturnValue::CONTINUE;
            }
            if !url.starts_with("http") && !url.starts_with("ws") {
                return ReturnValue::CONTINUE;
            }
            let page = self.shared.page.lock().unwrap().clone();
            let kind = sys::cef_resource_type_t::from(request.resource_type()) as i32;
            if blocked(self.id, &url, &page, kind) { ReturnValue::CANCEL } else { ReturnValue::CONTINUE }
        }

        fn on_protocol_execution(&self, _browser: Option<&mut Browser>, _frame: Option<&mut Frame>, _request: Option<&mut Request>, allow_os_execution: Option<&mut i32>) {
            if let Some(a) = allow_os_execution {
                *a = 0; // other apps' links go through Valerie, which asks first (on_before_browse)
            }
        }
    }
}

wrap_focus_handler! {
    struct Focus {
        id: u64,
    }

    impl FocusHandler {
        fn on_set_focus(&self, _browser: Option<&mut Browser>, source: FocusSource) -> i32 {
            // A page that loads doesn't take the keyboard from what you're typing in.
            (source == FocusSource::NAVIGATION) as i32
        }

        fn on_got_focus(&self, browser: Option<&mut Browser>) {
            if !own_page(self.id, &browser) {
                return;
            }
            emit(self.id, json!({ "on": "focus" }));
        }
    }
}

wrap_permission_handler! {
    struct Permissions {
        id: u64,
    }

    impl PermissionHandler {
        fn on_request_media_access_permission(&self, _browser: Option<&mut Browser>, _frame: Option<&mut Frame>, requesting_origin: Option<&CefString>, requested_permissions: u32, callback: Option<&mut MediaAccessCallback>) -> i32 {
            let Some(cb) = callback else { return 0 };
            // 1 = microphone, 2 = camera, 4 and 8 = the screen's sound and picture.
            let kinds: Vec<&str> = [(1, "microphone"), (2, "camera"), (12, "screen")].iter().filter(|(bit, _)| requested_permissions & bit != 0).map(|(_, n)| *n).collect();
            ask(self.id, Question::Media(cb.clone(), requested_permissions), json!({ "on": "permission", "kinds": kinds, "origin": s(requesting_origin) }));
            1
        }

        fn on_show_permission_prompt(&self, _browser: Option<&mut Browser>, _prompt_id: u64, requesting_origin: Option<&CefString>, requested_permissions: u32, callback: Option<&mut PermissionPromptCallback>) -> i32 {
            let Some(cb) = callback else { return 0 };
            ask(self.id, Question::Permission(cb.clone()), json!({ "on": "permission", "kinds": permission_names(requested_permissions), "origin": s(requesting_origin) }));
            1
        }
    }
}

fn permission_names(asked: u32) -> Vec<&'static str> {
    use sys::cef_permission_request_types_t as T;
    [
        (T::CEF_PERMISSION_TYPE_GEOLOCATION as u32, "location"),
        (T::CEF_PERMISSION_TYPE_NOTIFICATIONS as u32, "notifications"),
        (T::CEF_PERMISSION_TYPE_CLIPBOARD as u32, "clipboard"),
        (T::CEF_PERMISSION_TYPE_MIDI_SYSEX as u32, "MIDI devices"),
        (T::CEF_PERMISSION_TYPE_MULTIPLE_DOWNLOADS as u32, "several downloads"),
        (T::CEF_PERMISSION_TYPE_LOCAL_FONTS as u32, "your fonts"),
    ]
    .into_iter()
    .filter(|(bit, _)| asked & bit != 0)
    .map(|(_, n)| n)
    .collect()
}

wrap_download_handler! {
    pub(crate) struct Downloads {
        id: u64,
    }

    impl DownloadHandler {
        fn can_download(&self, _browser: Option<&mut Browser>, _url: Option<&CefString>, _request_method: Option<&CefString>) -> i32 {
            1
        }

        fn on_before_download(&self, _browser: Option<&mut Browser>, download_item: Option<&mut DownloadItem>, suggested_name: Option<&CefString>, callback: Option<&mut BeforeDownloadCallback>) -> i32 {
            let (Some(item), Some(cb)) = (download_item, callback) else { return 1 };
            // No answer (cancelled in the save panel): not continuing it drops the download.
            if let Some(path) = decide(self.id, json!({ "ask": "download", "url": own(item.url()), "name": s(suggested_name) })).filter(|p| !p.is_empty()) {
                DOWNLOADS.with(|d| d.borrow_mut().insert(item.id(), path.clone()));
                cb.cont(Some(&path.as_str().into()), 0);
            } else {
                event(self.id, json!({ "on": "no_download" }));
            }
            1
        }

        fn on_download_updated(&self, _browser: Option<&mut Browser>, download_item: Option<&mut DownloadItem>, _callback: Option<&mut DownloadItemCallback>) {
            let Some(item) = download_item else { return };
            let done = item.is_complete() != 0;
            if !done && item.is_canceled() == 0 && item.is_interrupted() == 0 {
                return;
            }
            if let Some(path) = DOWNLOADS.with(|d| d.borrow_mut().remove(&item.id())) {
                // Straight to Valerie: a download can outlive the tab that started it.
                event(self.id, json!({ "on": "downloaded", "url": own(item.url()), "path": path, "ok": done }));
            }
        }
    }
}

wrap_find_handler! {
    struct Find {
        id: u64,
    }

    impl FindHandler {
        fn on_find_result(&self, _browser: Option<&mut Browser>, _identifier: i32, count: i32, _selection_rect: Option<&Rect>, active_match_ordinal: i32, final_update: i32) {
            if final_update != 0 {
                emit(self.id, json!({ "on": "found", "count": count, "at": active_match_ordinal }));
            }
        }
    }
}

wrap_jsdialog_handler! {
    struct Dialogs {
        id: u64,
    }

    impl JsdialogHandler {
        fn on_jsdialog(&self, _browser: Option<&mut Browser>, origin_url: Option<&CefString>, dialog_type: JsdialogType, message_text: Option<&CefString>, default_prompt_text: Option<&CefString>, callback: Option<&mut JsdialogCallback>, _suppress_message: Option<&mut i32>) -> i32 {
            let Some(cb) = callback else { return 0 };
            let kind = if dialog_type == JsdialogType::ALERT { "alert" } else if dialog_type == JsdialogType::CONFIRM { "confirm" } else { "prompt" };
            ask(self.id, Question::Dialog(cb.clone()), json!({ "on": "dialog", "kind": kind, "text": s(message_text), "default": s(default_prompt_text), "origin": s(origin_url) }));
            1
        }

        fn on_before_unload_dialog(&self, _browser: Option<&mut Browser>, _message_text: Option<&CefString>, is_reload: i32, callback: Option<&mut JsdialogCallback>) -> i32 {
            let Some(cb) = callback else { return 0 };
            ask(self.id, Question::Dialog(cb.clone()), json!({ "on": "dialog", "kind": "leave", "reload": is_reload != 0 }));
            1
        }
    }
}

const INSPECT: i32 = 26500; // the first of the ids CEF leaves to apps
const OPEN_LINK: i32 = 26501;
const COPY_LINK: i32 = 26502;
const SAVE_IMAGE: i32 = 26503;
const COPY_IMAGE_ADDRESS: i32 = 26504;
const COPY_ELEMENT: i32 = 26505;
/// "View Page Source", by CEF's name and by Chrome's.
const SOURCE: [i32; 2] = [132, 35002];
const PRINT: i32 = 35003;

wrap_context_menu_handler! {
    struct Menu {
        id: u64,
    }

    impl ContextMenuHandler {
        fn on_before_context_menu(&self, _browser: Option<&mut Browser>, _frame: Option<&mut Frame>, params: Option<&mut ContextMenuParams>, model: Option<&mut MenuModel>) {
            let (Some(params), Some(model)) = (params, model) else { return };
            if with(self.id, |v| v.full) == Some(true) {
                menu::tidy(model);
            }
            let mut at = 0;
            let mut add = |id: i32, label: &str| {
                model.insert_item_at(at, id, Some(&label.into()));
                at += 1;
            };
            if !own(params.link_url()).is_empty() {
                add(OPEN_LINK, "Open Link in New Tab");
                add(COPY_LINK, "Copy Link");
            }
            if params.has_image_contents() != 0 {
                add(SAVE_IMAGE, "Save Image");
                add(COPY_IMAGE_ADDRESS, "Copy Image Address");
            }
            if at > 0 {
                model.insert_separator_at(at);
            }
            model.add_separator();
            if let Some(label) = decide(self.id, json!({ "ask": "menu" })).filter(|l| !l.is_empty()) {
                model.add_item(COPY_ELEMENT, Some(&label.as_str().into()));
            }
            model.add_item(INSPECT, Some(&"Inspect Element".into()));
        }

        fn run_context_menu(&self, _browser: Option<&mut Browser>, _frame: Option<&mut Frame>, params: Option<&mut ContextMenuParams>, model: Option<&mut MenuModel>, callback: Option<&mut RunContextMenuCallback>) -> i32 {
            let (Some(params), Some(model), Some(callback)) = (params, model, callback) else { return 0 };
            let Some(Some(view)) = with(self.id, |v| v.parent.clone().filter(|_| v.full)) else { return 0 };
            menu::show(view, params.xcoord(), params.ycoord(), model, callback);
            1
        }

        fn on_context_menu_command(&self, browser: Option<&mut Browser>, _frame: Option<&mut Frame>, params: Option<&mut ContextMenuParams>, command_id: i32, _event_flags: EventFlags) -> i32 {
            let (Some(b), Some(params)) = (browser, params) else { return 0 };
            match command_id {
                INSPECT => run(self.id, b, json!({ "do": "devtools", "open": true, "x": params.xcoord(), "y": params.ycoord() })),
                OPEN_LINK => emit(self.id, json!({ "on": "open_tab", "url": own(params.link_url()) })),
                COPY_LINK => emit(self.id, json!({ "on": "copy", "text": own(params.link_url()) })),
                SAVE_IMAGE => run(self.id, b, json!({ "do": "download", "url": own(params.source_url()) })),
                COPY_ELEMENT => emit(self.id, json!({ "on": "copy_element" })),
                PRINT => run(self.id, b, json!({ "do": "print" })),
                id if SOURCE.contains(&id) => emit(self.id, json!({ "on": "view_source" })),
                COPY_IMAGE_ADDRESS => emit(self.id, json!({ "on": "copy", "text": own(params.source_url()) })),
                _ => return 0,
            }
            1
        }
    }
}
