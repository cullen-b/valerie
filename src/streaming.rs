//! Streaming mode (toggle_streaming_mode, the `streaming` settings): ui/streaming.js covers private details in every page, frame
//! and window of Valerie, from before a page first paints. It runs in a JavaScript world of its own, so pages can't see it.
use crate::config::StreamingConfig;
use serde_json::json;
use std::sync::Mutex;

/// What pages run while it's on.
static SOURCE: Mutex<Option<String>> = Mutex::new(None);
/// The event that ends it in Chromium's pop-ups and in frames that have a process of their own.
static STOP: std::sync::OnceLock<String> = std::sync::OnceLock::new();

pub fn stop_event() -> &'static str {
    STOP.get_or_init(|| format!("v{}", &crate::mcp::random_hex()[..16]))
}

pub fn source() -> Option<String> {
    SOURCE.lock().ok()?.clone()
}

fn made(c: &StreamingConfig) -> String {
    let words: Vec<&str> = c.words.iter().map(|w| w.trim()).filter(|w| w.chars().count() >= 2).collect();
    let js = |s: String| s.replace('\u{2028}', "\\u2028").replace('\u{2029}', "\\u2029");
    format!("document.addEventListener({}, (\n{}\n)({}, {}), {{ once: true }});", json!(stop_event()), crate::app::ui("streaming.js"), json!(c.hide), js(json!(words).to_string()))
}

/// Text for the places that scripts don't reach: menus and window titles.
pub fn cover(text: &str, c: &StreamingConfig) -> String {
    let mut out = crate::mcp::redact(text, &mut Default::default());
    for w in c.words.iter().map(|w| w.trim()).filter(|w| w.chars().count() >= 2) {
        let small = |s: &str| s.chars().flat_map(char::to_lowercase).collect::<Vec<char>>();
        let (word, mut from) = (small(w), 0);
        loop {
            let chars: Vec<char> = out.chars().collect();
            // Only when lower case takes no other number of letters, so places in both texts are the same.
            let lower = small(&out);
            if lower.len() != chars.len() {
                break;
            }
            let Some(at) = (from..lower.len()).find(|&i| lower[i..].starts_with(&word)) else { break };
            out = chars[..at].iter().chain("•••".chars().collect::<Vec<_>>().iter()).chain(&chars[at + word.len()..]).collect();
            from = at + 3;
        }
    }
    out
}

/// The first of these apps (by name, as in the Dock) that's running.
pub fn running(apps: &[String]) -> Option<String> {
    let open = names();
    apps.iter().find(|a| open.iter().any(|o| o.eq_ignore_ascii_case(a.trim()))).cloned()
}

#[cfg(not(target_os = "macos"))]
mod other {
    pub fn names() -> Vec<String> {
        vec![]
    }
    pub fn watch_views() {}
    pub fn watch_apps(_changed: impl Fn() + 'static) {}
    pub fn everywhere() {}
}
#[cfg(not(target_os = "macos"))]
pub use other::*;
#[cfg(target_os = "macos")]
pub use mac::*;

/// On with these settings, or off, in everything that's open and in what opens from now on.
pub fn set(c: Option<&StreamingConfig>) {
    let new = c.map(made);
    if let Ok(mut s) = SOURCE.lock() {
        if *s == new {
            return;
        }
        *s = new;
    }
    everywhere();
}

#[cfg(target_os = "macos")]
mod mac {
    use objc2::rc::{Retained, Weak};
    use objc2::runtime::{AnyClass, AnyObject, Imp, Sel};
    use objc2::{class, msg_send, sel};
    use objc2_foundation::{NSRect, NSString};
    use std::cell::RefCell;

    type Init = unsafe extern "C-unwind" fn(*mut AnyObject, Sel, NSRect, *mut AnyObject) -> *mut AnyObject;
    static mut INIT: Option<Init> = None;

    thread_local! {
        /// Every web view in the app: tabs, Valerie's own pages, pop-ups and extensions' windows.
        static VIEWS: RefCell<Vec<Weak<AnyObject>>> = const { RefCell::new(Vec::new()) };
        /// The script as WebKit has it, and who it was given to.
        static GIVEN: RefCell<Option<(Retained<AnyObject>, Vec<Weak<AnyObject>>)>> = const { RefCell::new(None) };
        static WORLD: Retained<AnyObject> = world();
    }

    /// A world that also sees into closed shadow roots, where Valerie's own menus on pages are, if this macOS has such worlds.
    fn world() -> Retained<AnyObject> {
        unsafe {
            let name = NSString::from_str("valerie-streaming");
            if let Some(cls) = AnyClass::get(c"_WKContentWorldConfiguration") {
                let c: Retained<AnyObject> = msg_send![cls, new];
                let sees: bool = msg_send![&*c, respondsToSelector: sel!(setAllowAccessToClosedShadowRoots:)];
                let makes: bool = msg_send![class!(WKContentWorld), respondsToSelector: sel!(_worldWithConfiguration:)];
                if sees && makes {
                    let _: () = msg_send![&*c, setName: &*name];
                    let _: () = msg_send![&*c, setAllowAccessToClosedShadowRoots: true];
                    return msg_send![class!(WKContentWorld), _worldWithConfiguration: &*c];
                }
            }
            msg_send![class!(WKContentWorld), worldWithName: &*name]
        }
    }

    unsafe fn give(controller: *mut AnyObject) {
        GIVEN.with_borrow_mut(|g| {
            let Some((script, to)) = g else { return };
            if controller.is_null() || to.iter().any(|w| w.load().is_some_and(|c| std::ptr::eq(Retained::as_ptr(&c), controller))) {
                return;
            }
            unsafe {
                let _: () = msg_send![controller, addUserScript: &**script];
                to.extend(Retained::retain(controller).map(|c| Weak::from_retained(&c)));
            }
        });
    }

    /// Know every web view from its start; call once, before the first.
    pub fn watch_views() {
        unsafe extern "C-unwind" fn init(this: *mut AnyObject, s: Sel, frame: NSRect, config: *mut AnyObject) -> *mut AnyObject {
            unsafe {
                if !config.is_null() {
                    give(msg_send![config, userContentController]);
                }
                let Some(before) = INIT else { return std::ptr::null_mut() };
                let made = before(this, s, frame, config);
                if let Some(v) = Retained::retain(made) {
                    VIEWS.with_borrow_mut(|all| {
                        all.retain(|w| w.load().is_some());
                        all.push(Weak::from_retained(&v));
                    });
                }
                made
            }
        }
        static ONCE: std::sync::Once = std::sync::Once::new();
        ONCE.call_once(|| unsafe {
            let Some(cls) = AnyClass::get(c"WKWebView") else { return };
            let m = objc2::ffi::class_getInstanceMethod(cls, sel!(initWithFrame:configuration:));
            if m.is_null() {
                return;
            }
            let before = objc2::ffi::method_getImplementation(m);
            INIT = before.map(|b| std::mem::transmute::<Imp, Init>(b));
            objc2::ffi::method_setImplementation(m as *mut _, std::mem::transmute::<Init, Imp>(init));
        });
    }

    /// Take the old script away, give the new one (if any), and do the same for the pages that are open.
    pub fn everywhere() {
        let new = super::source();
        unsafe {
            if let Some((script, to)) = GIVEN.take() {
                for c in to.iter().filter_map(Weak::load) {
                    let can: bool = msg_send![&*c, respondsToSelector: sel!(_removeUserScript:)];
                    if can {
                        let _: () = msg_send![&*c, _removeUserScript: &*script];
                    }
                }
            }
            if let Some(js) = &new {
                let source = NSString::from_str(js);
                let script: objc2::rc::Allocated<AnyObject> = msg_send![class!(WKUserScript), alloc];
                let script: Retained<AnyObject> = WORLD.with(|w| msg_send![script, initWithSource: &*source, injectionTime: 0isize, forMainFrameOnly: false, inContentWorld: &**w]);
                GIVEN.set(Some((script, Vec::new())));
            }
            let views: Vec<Retained<AnyObject>> = VIEWS.with_borrow(|all| all.iter().filter_map(Weak::load).collect());
            let js = NSString::from_str(&new.clone().unwrap_or_else(|| "globalThis.valerieStreaming && globalThis.valerieStreaming()".into()));
            for v in views {
                let config: Retained<AnyObject> = msg_send![&*v, configuration];
                give(msg_send![&*config, userContentController]);
                run(&v, std::ptr::null_mut(), &js);
                let can: bool = msg_send![&*v, respondsToSelector: sel!(_frames:)];
                if can {
                    let (view, js) = (v.clone(), js.clone());
                    let told = block2::RcBlock::new(move |root: *mut AnyObject| {
                        if !root.is_null() {
                            below(&view, root, &js);
                        }
                    });
                    let _: () = msg_send![&*v, _frames: &*told];
                }
            }
        }
        crate::chromium_view::stream(new.as_deref());
    }

    unsafe fn run(view: &AnyObject, frame: *mut AnyObject, js: &NSString) {
        let nothing: Option<&block2::Block<dyn Fn(*mut AnyObject, *mut AnyObject)>> = None;
        WORLD.with(|w| {
            let _: () = unsafe { msg_send![view, evaluateJavaScript: js, inFrame: frame, inContentWorld: &**w, completionHandler: nothing] };
        });
    }

    unsafe fn below(view: &AnyObject, node: *mut AnyObject, js: &NSString) {
        unsafe {
            let children: *mut AnyObject = msg_send![node, childFrames];
            let n: usize = if children.is_null() { 0 } else { msg_send![children, count] };
            for i in 0..n {
                let child: *mut AnyObject = msg_send![children, objectAtIndex: i];
                let info: *mut AnyObject = msg_send![child, info];
                if !info.is_null() {
                    run(view, info, js);
                }
                below(view, child, js);
            }
        }
    }

    pub fn names() -> Vec<String> {
        unsafe {
            let ws: Retained<AnyObject> = msg_send![class!(NSWorkspace), sharedWorkspace];
            let apps: Retained<AnyObject> = msg_send![&*ws, runningApplications];
            let n: usize = msg_send![&*apps, count];
            (0..n)
                .filter_map(|i| {
                    let a: *mut AnyObject = msg_send![&*apps, objectAtIndex: i];
                    let name: Option<Retained<NSString>> = msg_send![a, localizedName];
                    name.map(|n| n.to_string())
                })
                .collect()
        }
    }

    /// Calls `changed` when an app opens or quits.
    pub fn watch_apps(changed: impl Fn() + 'static) {
        let told = block2::RcBlock::new(move |_note: *mut AnyObject| changed());
        unsafe {
            let ws: Retained<AnyObject> = msg_send![class!(NSWorkspace), sharedWorkspace];
            let center: Retained<AnyObject> = msg_send![&*ws, notificationCenter];
            for name in ["NSWorkspaceDidLaunchApplicationNotification", "NSWorkspaceDidTerminateApplicationNotification"] {
                let none = std::ptr::null_mut::<AnyObject>();
                let _: *mut AnyObject = msg_send![&*center, addObserverForName: &*NSString::from_str(name), object: none, queue: none, usingBlock: &*told];
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn titles_and_menus_are_covered_too() {
        let c = StreamingConfig { words: vec!["Main Street".into(), "x".into()], ..Default::default() };
        let out = cover("Inbox - jo@example.com - 12 main street, MAIN STREET x", &c);
        assert!(!out.contains("jo@") && !out.to_lowercase().contains("main street") && out.contains("Inbox") && out.ends_with(" x"), "{out}");
        assert_eq!(cover("İstanbul Main Street", &c), "İstanbul Main Street", "never a cut in the wrong place");
    }
}
