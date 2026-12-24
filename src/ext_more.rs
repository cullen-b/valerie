//! What Chrome gives extensions and WebKit's engine leaves to the browser (macOS): answers to the extension shim
//! (ui/extension-shim.js) for idle, clipboard, notifications, offscreen documents and side panels; extensions' items in
//! a page's right-click menu; and their keyboard shortcuts.
use objc2::rc::Retained;
use objc2::runtime::{AnyClass, AnyObject, AnyProtocol, Imp, NSObject, NSObjectProtocol, Sel};
use objc2::{class, define_class, msg_send, sel, ClassType, DefinedClass, MainThreadMarker, MainThreadOnly};
use objc2_foundation::{NSPoint, NSRect, NSSize, NSString};
use serde_json::{json, Value};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;

/// The shim asks with `chrome.tabs.create` for an address under this one; the answer comes back in the error it gets.
pub const ADDRESS: &str = "https://valerie.invalid/";
const REPLY: &str = "VALERIE_REPLY:";
const REPLY_END: &str = ":VALERIE_END";

thread_local! {
    /// Offscreen documents (chrome.offscreen), one per extension: pages that run out of sight.
    static OFFSCREEN: RefCell<HashMap<String, Retained<AnyObject>>> = RefCell::new(HashMap::new());
    /// The side panel showing for each extension, alongside its close-watching delegate.
    static PANELS: RefCell<HashMap<String, (Retained<AnyObject>, Retained<PanelDelegate>)>> = RefCell::new(HashMap::new());
}

#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGEventSourceSecondsSinceLastEventType(state: i32, kind: u32) -> f64;
    fn CGSessionCopyCurrentDictionary() -> *mut AnyObject;
}

/// The error WebKit hands back to the shim, carrying the answer.
pub fn reply(answer: &Value) -> Retained<AnyObject> {
    // WebKit adds a full stop to the message, so the answer ends with a marker.
    let text = NSString::from_str(&format!("{REPLY}{answer}{REPLY_END}"));
    let key = NSString::from_str("NSLocalizedDescription");
    let domain = NSString::from_str("Valerie");
    unsafe {
        let info: *mut AnyObject = msg_send![class!(NSDictionary), dictionaryWithObject: &*text, forKey: &*key];
        let e: *mut AnyObject = msg_send![class!(NSError), errorWithDomain: &*domain, code: 1isize, userInfo: info];
        Retained::retain(e).expect("NSError")
    }
}

/// Whether the extension's manifest asks for `permission` (read from the manifest: WebKit drops ones it doesn't know).
fn asks_for(ctx: *mut AnyObject, permission: &str) -> bool {
    unsafe {
        let ext: *mut AnyObject = msg_send![ctx, webExtension];
        if ext.is_null() {
            return false;
        }
        let manifest: *mut AnyObject = msg_send![ext, manifest];
        let perms: *mut AnyObject = if manifest.is_null() { manifest } else { msg_send![manifest, objectForKey: &*NSString::from_str("permissions")] };
        let is_list: bool = !perms.is_null() && msg_send![perms, isKindOfClass: class!(NSArray)];
        is_list && msg_send![perms, containsObject: &*NSString::from_str(permission)]
    }
}

/// Whether `url` is one of this extension's own pages.
fn own_page(ctx: *mut AnyObject, url: &str) -> bool {
    unsafe {
        let base: *mut AnyObject = msg_send![ctx, baseURL];
        let s: *mut NSString = if base.is_null() { std::ptr::null_mut() } else { msg_send![base, absoluteString] };
        !s.is_null() && url.starts_with(&(*s).to_string())
    }
}

/// "active", "idle" (no input for `threshold` seconds) or "locked", as chrome.idle reports it.
fn idle_state(threshold: f64) -> &'static str {
    unsafe {
        let session = CGSessionCopyCurrentDictionary();
        if !session.is_null() {
            let locked: *mut AnyObject = msg_send![session, objectForKey: &*NSString::from_str("CGSSessionScreenIsLocked")];
            let locked = !locked.is_null() && msg_send![locked, boolValue];
            let _: () = msg_send![session, release];
            if locked {
                return "locked";
            }
        }
        if CGEventSourceSecondsSinceLastEventType(0, u32::MAX) >= threshold.max(15.0) { "idle" } else { "active" }
    }
}

fn pasteboard() -> *mut AnyObject {
    unsafe { msg_send![class!(NSPasteboard), generalPasteboard] }
}

/// Answer one request from the shim of the extension `name` (`url` is the address it asked to open).
pub fn answer(name: &str, ctx: *mut AnyObject, url: &str, ask: &dyn Fn(crate::extensions::Ask)) -> Value {
    let Ok(u) = url::Url::parse(url) else { return json!({ "error": "bad request" }) };
    let what = u.path().trim_start_matches('/').to_string();
    let args: Value = u.query_pairs().find(|(k, _)| k == "q").and_then(|(_, v)| serde_json::from_str(&v).ok()).unwrap_or_default();
    let text = |k: &str| args[k].as_str().unwrap_or("").to_string();
    match what.as_str() {
        "idle" => json!({ "state": idle_state(args["threshold"].as_f64().unwrap_or(60.0)) }),
        // extensions.log_page_problems: WebKit on macOS 26 doesn't list errors from extension pages and workers, so the shim sends them.
        "log" => {
            crate::log::line("extensions", format!("{name}: {}", text("text").chars().take(500).collect::<String>()));
            json!({ "ok": true })
        }
        "clipboard_read" if asks_for(ctx, "clipboardRead") => unsafe {
            let s: *mut NSString = msg_send![pasteboard(), stringForType: &*NSString::from_str("public.utf8-plain-text")];
            json!({ "text": if s.is_null() { String::new() } else { (*s).to_string() } })
        },
        "clipboard_write" if asks_for(ctx, "clipboardWrite") => unsafe {
            let pb = pasteboard();
            let _: isize = msg_send![pb, clearContents];
            let ok: bool = msg_send![pb, setString: &*NSString::from_str(&text("text")), forType: &*NSString::from_str("public.utf8-plain-text")];
            json!({ "ok": ok })
        },
        "notify" if asks_for(ctx, "notifications") => {
            ask(crate::extensions::Ask::Notify { name: name.to_string(), title: text("title"), message: text("message") });
            json!({ "ok": true })
        }
        "offscreen_open" if asks_for(ctx, "offscreen") => {
            let page = text("url");
            if !own_page(ctx, &page) {
                return json!({ "error": "an offscreen document must be one of the extension's own pages" });
            }
            if OFFSCREEN.with_borrow(|o| o.contains_key(name)) {
                return json!({ "error": "Only a single offscreen document may be created." });
            }
            match hidden_page(ctx, &page) {
                Some(v) => {
                    OFFSCREEN.with_borrow_mut(|o| o.insert(name.to_string(), v));
                    json!({ "ok": true })
                }
                None => json!({ "error": "the offscreen document couldn't be made" }),
            }
        }
        "offscreen_close" => {
            let gone = OFFSCREEN.with_borrow_mut(|o| o.remove(name));
            if let Some(v) = &gone {
                unsafe { close_page(v) };
            }
            json!({ "ok": gone.is_some() })
        }
        "offscreen_has" => json!({ "open": OFFSCREEN.with_borrow(|o| o.contains_key(name)) }),
        "side_panel_open" if asks_for(ctx, "sidePanel") => {
            let page = text("url");
            if !own_page(ctx, &page) {
                return json!({ "error": "a side panel must be one of the extension's own pages" });
            }
            ask(crate::extensions::Ask::Panel { name: name.to_string(), url: page });
            json!({ "ok": true })
        }
        "side_panel_close" => {
            if let Some((p, _)) = PANELS.with_borrow_mut(|p| p.remove(name)) {
                unsafe { close_popover(&p) };
            }
            json!({ "ok": true })
        }
        _ => json!({ "error": format!("Valerie can't do “{what}” for this extension") }),
    }
}

/// A blank web view bound to `ctx`'s configuration (not shown anywhere, occlusion detection enabled).
fn hidden_view(ctx: *mut AnyObject) -> Option<Retained<AnyObject>> {
    unsafe {
        let config: *mut AnyObject = msg_send![ctx, webViewConfiguration];
        if config.is_null() {
            return None;
        }
        let frame = NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(400.0, 600.0));
        let this: *mut AnyObject = msg_send![class!(WKWebView), alloc];
        let view: Option<Retained<AnyObject>> = Retained::from_raw(msg_send![this, initWithFrame: frame, configuration: config]);
        let view = view?;
        if msg_send![&*view, respondsToSelector: sel!(_setWindowOcclusionDetectionEnabled:)] {
            let _: () = msg_send![&*view, _setWindowOcclusionDetectionEnabled: true];
        }
        Some(view)
    }
}

/// A page of the extension, loaded in a web view that isn't shown anywhere.
fn hidden_page(ctx: *mut AnyObject, url: &str) -> Option<Retained<AnyObject>> {
    let view = hidden_view(ctx)?;
    unsafe {
        let u: *mut AnyObject = msg_send![class!(NSURL), URLWithString: &*NSString::from_str(url)];
        if u.is_null() {
            close_page(&view);
            return None;
        }
        let req: *mut AnyObject = msg_send![class!(NSURLRequest), requestWithURL: u];
        let _: *mut AnyObject = msg_send![&*view, loadRequest: req];
    }
    Some(view)
}

/// Tear down an extension WKWebView immediately so WebKit drops its WebPageProxy and can exit the idle extension process.
unsafe fn close_page(view: &AnyObject) {
    let nil: *mut AnyObject = std::ptr::null_mut();
    let _: () = msg_send![view, setNavigationDelegate: nil];
    let _: () = msg_send![view, setUIDelegate: nil];
    let _: () = msg_send![view, stopLoading];
    if msg_send![view, respondsToSelector: sel!(_close)] {
        let _: () = msg_send![view, _close];
    }
}

/// Close a side-panel popover and immediately tear down its WKWebView so it never pins the extension process open.
unsafe fn close_popover(pop: &AnyObject) {
    let nil: *mut AnyObject = std::ptr::null_mut();
    let _: () = msg_send![pop, setDelegate: nil];
    let vc: *mut AnyObject = msg_send![pop, contentViewController];
    if !vc.is_null() {
        let view: *mut AnyObject = msg_send![vc, view];
        if !view.is_null() {
            close_page(&*view);
        }
        let _: () = msg_send![pop, setContentViewController: nil];
    }
    let shown: bool = msg_send![pop, isShown];
    if shown {
        let _: () = msg_send![pop, close];
    }
}

define_class!(
    #[unsafe(super(NSObject))]
    #[thread_kind = MainThreadOnly]
    #[name = "ValerieExtPanelDelegate"]
    #[ivars = String]
    struct PanelDelegate;

    impl PanelDelegate {
        #[unsafe(method(popoverDidClose:))]
        fn did_close(&self, _note: *mut AnyObject) {
            let _keep = unsafe { Retained::retain(self as *const Self as *mut Self) };
            if let Some((pop, _)) = PANELS.with_borrow_mut(|m| m.remove(self.ivars().as_str())) {
                unsafe { close_popover(&pop) };
            }
        }
    }

    unsafe impl NSObjectProtocol for PanelDelegate {}
);

/// Whether any extension side panel is currently showing.
pub fn any_panel_open() -> bool {
    PANELS.with_borrow(|m| !m.is_empty())
}

/// Show the extension's side panel page in a panel next to `x, y` of `view`, `height` points tall.
pub fn show_panel(name: &str, ctx: *mut AnyObject, url: &str, view: *mut AnyObject, x: f64, y: f64, height: f64) {
    if let Some((p, _)) = PANELS.with_borrow_mut(|p| p.remove(name)) {
        unsafe { close_popover(&p) };
    }
    let Some(page) = hidden_page(ctx, url) else { return };
    let mtm = MainThreadMarker::new().expect("extension panels run on the main thread");
    unsafe {
        if let Some(proto) = AnyProtocol::get(c"NSPopoverDelegate") {
            let cls = PanelDelegate::class() as *const AnyClass as *mut AnyClass;
            let _ = objc2::ffi::class_addProtocol(cls, proto);
        }
        let delegate: Retained<PanelDelegate> = msg_send![super(PanelDelegate::alloc(mtm).set_ivars(name.to_string())), init];
        let size = NSSize::new(380.0, height.max(300.0));
        let _: () = msg_send![&*page, setFrame: NSRect::new(NSPoint::new(0.0, 0.0), size)];
        let vc: *mut AnyObject = msg_send![class!(NSViewController), new];
        let _: () = msg_send![vc, setView: &*page];
        let pop: *mut AnyObject = msg_send![class!(NSPopover), new];
        let _: () = msg_send![pop, setContentViewController: vc];
        let _: () = msg_send![vc, release];
        let _: () = msg_send![pop, setContentSize: size];
        // NSPopoverBehaviorTransient: a click elsewhere closes it.
        let _: () = msg_send![pop, setBehavior: 1isize];
        let _: () = msg_send![pop, setDelegate: &*delegate];
        let rect = NSRect::new(NSPoint::new(x, y), NSSize::new(1.0, 1.0));
        let _: () = msg_send![pop, showRelativeToRect: rect, ofView: view, preferredEdge: 1usize];
        if let Some(p) = Retained::from_raw(pop) {
            PANELS.with_borrow_mut(|m| m.insert(name.to_string(), (p, delegate)));
        }
    }
}

/// Forget an extension's out-of-sight pages (it was turned off).
pub fn forget(name: &str) {
    SIGN_IN_EXTS.with_borrow_mut(|p| p.retain(|n| n != name));
    if let Some(v) = OFFSCREEN.with_borrow_mut(|o| o.remove(name)) {
        unsafe { close_page(&v) };
    }
    if let Some((p, _)) = PANELS.with_borrow_mut(|p| p.remove(name)) {
        unsafe { close_popover(&p) };
    }
}

static mut MENU_BEFORE: Option<Imp> = None;

/// Valerie's own entry in pages' right-click menus: its words, whether a page (by address) gets it, and what a click does with
/// the page's view.
pub struct PageItem {
    pub label: String,
    pub shows: Box<dyn Fn(&str) -> bool>,
    pub clicked: Box<dyn Fn(*mut AnyObject)>,
}

thread_local! {
    static PAGE_ITEM: RefCell<Option<PageItem>> = const { RefCell::new(None) };
    static ITEM_TARGET: RefCell<Option<Retained<PageItemTarget>>> = const { RefCell::new(None) };
}

pub fn set_page_item(item: PageItem) {
    PAGE_ITEM.set(Some(item));
    add_to_page_menus();
}

/// Its words for a page by address, if that gets one. Chromium's menus aren't WebKit's (chromium_view.rs).
pub fn page_item_label(url: &str) -> Option<String> {
    PAGE_ITEM.with_borrow(|p| p.as_ref().filter(|p| (p.shows)(url)).map(|p| p.label.clone()))
}

pub fn page_item_clicked(view: *mut AnyObject) {
    PAGE_ITEM.with_borrow(|p| if let Some(p) = p { (p.clicked)(view) });
}

define_class!(
    #[unsafe(super(NSObject))]
    #[thread_kind = MainThreadOnly]
    #[name = "ValeriePageItemTarget"]
    struct PageItemTarget;

    impl PageItemTarget {
        #[unsafe(method(valeriePageItem:))]
        fn clicked(&self, item: *mut AnyObject) {
            let view: *mut AnyObject = unsafe { msg_send![item, representedObject] };
            page_item_clicked(view);
        }
    }

    unsafe impl NSObjectProtocol for PageItemTarget {}
);

/// That entry for the page in `view`, if it gets one.
unsafe fn page_item(view: *mut AnyObject) -> Option<Retained<AnyObject>> {
    let mtm = MainThreadMarker::new()?;
    unsafe {
        let url: *mut AnyObject = msg_send![view, URL];
        let url: *mut NSString = if url.is_null() { return None } else { msg_send![url, absoluteString] };
        let url = url.as_ref()?.to_string();
        let label = page_item_label(&url)?;
        let target = ITEM_TARGET.with_borrow_mut(|t| t.get_or_insert_with(|| msg_send![PageItemTarget::alloc(mtm), init]).clone());
        let item: objc2::rc::Allocated<AnyObject> = msg_send![class!(NSMenuItem), alloc];
        let item: Retained<AnyObject> = msg_send![item, initWithTitle: &*NSString::from_str(&label), action: sel!(valeriePageItem:), keyEquivalent: &*NSString::from_str("")];
        let _: () = msg_send![&*item, setTarget: &*target];
        let _: () = msg_send![&*item, setRepresentedObject: view];
        Some(item)
    }
}

/// Valerie's own entry and extensions' items (`contextMenus`) at the end of every page's right-click menu.
pub fn add_to_page_menus() {
    type WillOpen = unsafe extern "C-unwind" fn(*mut AnyObject, Sel, *mut AnyObject, *mut AnyObject);
    unsafe extern "C-unwind" fn will_open(this: *mut AnyObject, s: Sel, menu: *mut AnyObject, event: *mut AnyObject) {
        if let Some(before) = unsafe { MENU_BEFORE } {
            let f: WillOpen = unsafe { std::mem::transmute(before) };
            unsafe { f(this, s, menu, event) };
        }
        let items = crate::extensions::menu_items_for_view(this);
        let own = unsafe { page_item(this) };
        if (items.is_empty() && own.is_none()) || menu.is_null() {
            return;
        }
        unsafe {
            let sep: *mut AnyObject = msg_send![class!(NSMenuItem), separatorItem];
            let _: () = msg_send![menu, addItem: sep];
            if let Some(item) = own {
                let _: () = msg_send![menu, addItem: &*item];
            }
            for item in items {
                let _: () = msg_send![menu, addItem: item];
            }
        }
    }
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| unsafe {
        let Some(cls) = AnyClass::get(c"WryWebView").or_else(|| AnyClass::get(c"WKWebView")) else { return };
        let s = sel!(willOpenMenu:withEvent:);
        let new: Imp = std::mem::transmute::<WillOpen, Imp>(will_open);
        let cls_ptr = cls as *const AnyClass as *mut AnyClass;
        let existing = objc2::ffi::class_getInstanceMethod(cls_ptr, s);
        if objc2::ffi::class_addMethod(cls_ptr, s, new, c"v@:@@".as_ptr()).as_bool() {
            // Added on this class: the inherited one (WKWebView's) runs first.
            MENU_BEFORE = if existing.is_null() { None } else { objc2::ffi::method_getImplementation(existing) };
        } else {
            let own = objc2::ffi::class_getInstanceMethod(cls_ptr, s);
            MENU_BEFORE = objc2::ffi::method_setImplementation(own as *mut _, new);
        }
    });
}

/// Whether the app's menus already use this key (Valerie's own shortcuts win over extensions').
fn menus_use(menu: *mut AnyObject, key: &str, mods: usize) -> bool {
    if menu.is_null() {
        return false;
    }
    unsafe {
        let n: isize = msg_send![menu, numberOfItems];
        for i in 0..n {
            let item: *mut AnyObject = msg_send![menu, itemAtIndex: i];
            let k: *mut NSString = msg_send![item, keyEquivalent];
            let m: usize = msg_send![item, keyEquivalentModifierMask];
            if !k.is_null() && (*k).to_string().to_lowercase() == key && (m & 0x1E0000) == mods {
                return true;
            }
            let sub: *mut AnyObject = msg_send![item, submenu];
            if menus_use(sub, key, mods) {
                return true;
            }
        }
    }
    false
}

/// Extensions' keyboard shortcuts (`commands`): a key press that matches one runs it, unless Valerie's menus use it.
pub fn watch_shortcuts() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| {
        let watch = block2::RcBlock::new(|event: *mut AnyObject| -> *mut AnyObject {
            let contexts = crate::extensions::contexts();
            if contexts.is_empty() {
                return event;
            }
            unsafe {
                let mods: usize = msg_send![event, modifierFlags];
                let mods = mods & 0x1E0000;
                if mods & 0x1C0000 == 0 {
                    // Without ⌘, ⌥ or ⌃ it's typing, not a shortcut.
                    return event;
                }
                for (_, ctx) in &contexts {
                    let cmd: *mut AnyObject = msg_send![&**ctx, commandForEvent: event];
                    if cmd.is_null() {
                        continue;
                    }
                    let k: *mut NSString = msg_send![event, charactersIgnoringModifiers];
                    let key = if k.is_null() { String::new() } else { (*k).to_string().to_lowercase() };
                    let app: *mut AnyObject = msg_send![class!(NSApplication), sharedApplication];
                    let main: *mut AnyObject = msg_send![app, mainMenu];
                    if menus_use(main, &key, mods) {
                        return event;
                    }
                    let _: () = msg_send![&**ctx, performCommand: cmd];
                    return std::ptr::null_mut();
                }
            }
            event
        });
        unsafe {
            // NSEventMaskKeyDown
            let _: *mut AnyObject = msg_send![class!(NSEvent), addLocalMonitorForEventsMatchingMask: 1u64 << 10, handler: &*watch];
        }
        std::mem::forget(watch);
    });
}

thread_local! {
    /// Extensions that fill in HTTP sign-in (webRequestAuthProvider). Kept as names only — never as persistent
    /// WKWebViews — because an always-open extension WKWebView pins the extension's WebContent process alive forever
    /// and prevents WebKit from reclaiming terminated MV3 service worker scopes.
    static SIGN_IN_EXTS: RefCell<Vec<String>> = const { RefCell::new(Vec::new()) };
    /// Short-lived hidden sign-in pages currently answering an HTTP 401/407 challenge; closed immediately on reply.
    static PENDING_SIGN_IN: RefCell<HashMap<u64, (Retained<AnyObject>, Retained<SignInNavDelegate>)>> = RefCell::new(HashMap::new());
    static NEXT_SIGN_IN: Cell<u64> = const { Cell::new(1) };
}

define_class!(
    #[unsafe(super(NSObject))]
    #[thread_kind = MainThreadOnly]
    #[name = "ValerieExtSignInNav"]
    #[ivars = RefCell<Option<Box<dyn FnOnce(bool)>>>]
    struct SignInNavDelegate;

    impl SignInNavDelegate {
        #[unsafe(method(webView:didFinishNavigation:))]
        fn did_finish(&self, _wv: *mut AnyObject, _nav: *mut AnyObject) {
            let _keep = unsafe { Retained::retain(self as *const Self as *mut Self) };
            if let Some(f) = self.ivars().borrow_mut().take() {
                f(true);
            }
        }

        #[unsafe(method(webView:didFailNavigation:withError:))]
        fn did_fail(&self, _wv: *mut AnyObject, _nav: *mut AnyObject, _err: *mut AnyObject) {
            let _keep = unsafe { Retained::retain(self as *const Self as *mut Self) };
            if let Some(f) = self.ivars().borrow_mut().take() {
                f(false);
            }
        }

        #[unsafe(method(webView:didFailProvisionalNavigation:withError:))]
        fn did_fail_provisional(&self, _wv: *mut AnyObject, _nav: *mut AnyObject, _err: *mut AnyObject) {
            let _keep = unsafe { Retained::retain(self as *const Self as *mut Self) };
            if let Some(f) = self.ivars().borrow_mut().take() {
                f(false);
            }
        }

        #[unsafe(method(webViewWebContentProcessDidTerminate:))]
        fn did_terminate(&self, _wv: *mut AnyObject) {
            let _keep = unsafe { Retained::retain(self as *const Self as *mut Self) };
            if let Some(f) = self.ivars().borrow_mut().take() {
                f(false);
            }
        }
    }

    unsafe impl NSObjectProtocol for SignInNavDelegate {}
);

/// The page that ui/extension-shim.js runs in for `sign_in` (written by `chrome_store::prepare`).
pub const SIGN_IN_PAGE: &str = "valerie-sign-in.html";

/// Record a loaded extension that answers HTTP sign-in; its helper page is opened on demand only when a site asks.
pub fn loaded(name: &str, ctx: *mut AnyObject, shimmed: bool) {
    if !shimmed || !asks_for(ctx, "webRequestAuthProvider") {
        return;
    }
    SIGN_IN_EXTS.with_borrow_mut(|p| {
        if !p.iter().any(|n| n == name) {
            p.push(name.to_string());
        }
    });
}

/// What a site asking for a name and password told WebKit (becomes webRequest.onAuthRequired's details).
pub struct SignIn {
    pub url: String,
    pub host: String,
    pub port: isize,
    pub scheme: String,
    pub realm: String,
}

/// Ask each extension that fills in HTTP sign-in for a name and password, one after another; `answer` gets the first.
pub fn sign_in(ask: SignIn, answer: Box<dyn FnOnce(Option<(String, String)>)>) {
    let names: Vec<String> = SIGN_IN_EXTS.with_borrow(|p| p.clone());
    if names.is_empty() {
        return answer(None);
    }
    let details = json!({ "url": ask.url, "scheme": ask.scheme, "realm": ask.realm, "challenger": { "host": ask.host, "port": ask.port } });
    next(names, details.to_string(), answer);
}

fn finish_pending_sign_in(id: u64) {
    if let Some((page, _)) = PENDING_SIGN_IN.with_borrow_mut(|m| m.remove(&id)) {
        unsafe { close_page(&page) };
    }
}

fn next(mut names: Vec<String>, details: String, answer: Box<dyn FnOnce(Option<(String, String)>)>) {
    let Some(name) = names.pop() else { return answer(None) };
    let Some(ctx) = crate::extensions::context_for(&name) else { return next(names, details, answer) };
    let base = unsafe {
        let b: *mut AnyObject = msg_send![&*ctx, baseURL];
        let s: *mut NSString = if b.is_null() { std::ptr::null_mut() } else { msg_send![b, absoluteString] };
        if s.is_null() { return next(names, details, answer) } else { (*s).to_string() }
    };
    let Some(page) = hidden_view(Retained::as_ptr(&ctx) as *mut AnyObject) else {
        return next(names, details, answer);
    };
    let Some(mtm) = MainThreadMarker::new() else {
        unsafe { close_page(&page) };
        return next(names, details, answer);
    };
    let id = NEXT_SIGN_IN.get();
    NEXT_SIGN_IN.set(id + 1);
    let state = std::rc::Rc::new(RefCell::new(Some((names, details, answer))));
    let state_nav = state.clone();
    let page_for_js = page.clone();
    let on_ready: Box<dyn FnOnce(bool)> = Box::new(move |ok| {
        if !ok {
            finish_pending_sign_in(id);
            if let Some((names, details, answer)) = state_nav.borrow_mut().take() {
                next(names, details, answer);
            }
            return;
        }
        let details_str = state_nav.borrow().as_ref().map(|(_, d, _)| d.clone()).unwrap_or_default();
        let state_js = state_nav.clone();
        let block = block2::RcBlock::new(move |result: *mut AnyObject, err: *mut AnyObject| {
            finish_pending_sign_in(id);
            let Some((names, details, answer)) = state_js.borrow_mut().take() else { return };
            if !err.is_null() {
                let why: *mut NSString = unsafe { msg_send![err, localizedDescription] };
                crate::log::line("extensions", format!("an extension couldn't be asked for a sign-in: {}", unsafe { why.as_ref() }.map(|w| w.to_string()).unwrap_or_default()));
            }
            let text = unsafe {
                let is_text: bool = !result.is_null() && msg_send![result, isKindOfClass: class!(NSString)];
                if is_text { (*(result as *mut NSString)).to_string() } else { String::new() }
            };
            let v: Value = serde_json::from_str(&text).unwrap_or_default();
            let c = &v["authCredentials"];
            match (c["username"].as_str(), c["password"].as_str()) {
                (Some(u), Some(p)) => answer(Some((u.to_string(), p.to_string()))),
                _ => next(names, details, answer),
            }
        });
        unsafe {
            let body = NSString::from_str("return JSON.stringify(await window.__valerieSignIn(JSON.parse(d)) || {});");
            let key = NSString::from_str("d");
            let value = NSString::from_str(&details_str);
            let args: *mut AnyObject = msg_send![class!(NSDictionary), dictionaryWithObject: &*value, forKey: &*key];
            let world: *mut AnyObject = msg_send![class!(WKContentWorld), pageWorld];
            let _: () = msg_send![&*page_for_js, callAsyncJavaScript: &*body, arguments: args, inFrame: std::ptr::null_mut::<AnyObject>(), inContentWorld: world, completionHandler: &*block];
        }
    });
    unsafe {
        if let Some(proto) = AnyProtocol::get(c"WKNavigationDelegate") {
            let cls = SignInNavDelegate::class() as *const AnyClass as *mut AnyClass;
            let _ = objc2::ffi::class_addProtocol(cls, proto);
        }
        let nav: Retained<SignInNavDelegate> = msg_send![super(SignInNavDelegate::alloc(mtm).set_ivars(RefCell::new(Some(on_ready)))), init];
        let _: () = msg_send![&*page, setNavigationDelegate: &*nav];
        let u: *mut AnyObject = msg_send![class!(NSURL), URLWithString: &*NSString::from_str(&format!("{base}{SIGN_IN_PAGE}"))];
        if u.is_null() {
            close_page(&page);
            if let Some((names, details, answer)) = state.borrow_mut().take() {
                next(names, details, answer);
            }
            return;
        }
        PENDING_SIGN_IN.with_borrow_mut(|m| m.insert(id, (page.clone(), nav)));
        let req: *mut AnyObject = msg_send![class!(NSURLRequest), requestWithURL: u];
        let _: *mut AnyObject = msg_send![&*page, loadRequest: req];
        // Safety timeout so an unresponsive extension page never hangs an HTTP auth prompt or leaks a WKWebView.
        let timeout = block2::RcBlock::new(move |_timer: *mut AnyObject| {
            if let Some((names, details, answer)) = state.borrow_mut().take() {
                finish_pending_sign_in(id);
                next(names, details, answer);
            }
        });
        let _: *mut AnyObject = msg_send![class!(NSTimer), scheduledTimerWithTimeInterval: 6.0f64, repeats: false, block: &*timeout];
    }
}
