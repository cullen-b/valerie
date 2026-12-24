//! Chrome's DevTools in the tab that they're for. CEF only opens them in a window of their own and tells them that they can't
//! dock, so docking is done here: they hear that they can, their view moves behind the page's, and the page goes where they
//! say, as in Chrome. Which side they dock on, or a window of their own, is their own menu's to say, and they remember it.
use crate::full::{self, inside, window_of};
use crate::view::{self, with, Downloads};
use cef::*;
use objc2::rc::Retained;
use objc2::runtime::AnyObject;
use objc2::msg_send;
use objc2_foundation::NSRect;
use serde_json::{json, Value};
use std::cell::RefCell;
use std::collections::HashMap;

type This = *mut AnyObject;

struct Tools {
    browser: Browser,
    /// Their page's view, once found, and where it was in their window.
    view: Option<(Retained<AnyObject>, Retained<AnyObject>)>,
    /// None until they said.
    docked: Option<bool>,
    /// Around the page, and the page's view that has it.
    room: [f64; 4],
    page: Option<Retained<AnyObject>>,
}

thread_local!(static OPEN: RefCell<HashMap<u64, Tools>> = RefCell::new(HashMap::new()));

/// Runs in the DevTools page before anything of its own: `can_dock` is how Chrome tells it, and these two are what it asks of
/// Chrome's window then.
const DOCKING: &str = "(() => {
    const ipc = window.ipc, tell = v => ipc.postMessage(JSON.stringify(v));
    delete window.ipc;
    if (window !== top || location.protocol !== 'devtools:') return;
    if (!/[?&]can_dock=/.test(location.search)) history.replaceState(null, '', location.pathname + location.search + (location.search ? '&' : '?') + 'can_dock=true' + location.hash);
    const teach = host => {
        host.setIsDocked = (docked, done) => { tell({ docked }); if (done) setTimeout(() => done(null)); };
        host.setInspectedPageBounds = b => tell({ page: [b.x, b.y, b.width, b.height] });
        return host;
    };
    let host = window.InspectorFrontendHost;
    if (host) teach(host);
    else Object.defineProperty(window, 'InspectorFrontendHost', { configurable: true, enumerable: true, get: () => host, set: h => { host = h && teach(h); } });
})()";

pub fn open(id: u64, host: &BrowserHost, at: Option<Point>) {
    if let Some(c) = host.request_context() {
        full::roomy_devtools(&c);
    }
    host.show_dev_tools(Some(&WindowInfo::default()), None, Some(&BrowserSettings::default()), at.as_ref());
    if docked(id) {
        focus(id);
    }
}

fn docked(id: u64) -> bool {
    OPEN.with_borrow(|o| o.get(&id).is_some_and(|t| t.docked == Some(true)))
}

fn focus(id: u64) {
    if let Some(h) = OPEN.with_borrow(|o| o.get(&id).and_then(|t| t.browser.host())) {
        h.set_focus(1);
    }
}

/// They're about to be made for a page of ours. Their window stays unseen until they say that they want one.
pub fn coming(id: u64, client: Option<&mut Option<Client>>, extra: Option<&mut Option<DictionaryValue>>) {
    let (Some(client), Some(extra), Some(d)) = (client, extra, dictionary_value_create()) else { return };
    d.set_string(Some(&"scripts".into()), Some(&json!([[DOCKING, true]]).to_string().as_str().into()));
    *extra = Some(d);
    *client = Some(DevTools::new(id));
    full::making_tools();
}

wrap_client! {
    struct DevTools { id: u64 }

    impl Client {
        fn life_span_handler(&self) -> Option<LifeSpanHandler> { Some(Life::new(self.id)) }
        fn download_handler(&self) -> Option<DownloadHandler> { Some(Downloads::new(self.id)) }

        fn on_process_message_received(&self, _browser: Option<&mut Browser>, _frame: Option<&mut Frame>, _source_process: ProcessId, message: Option<&mut ProcessMessage>) -> i32 {
            let Some(args) = message.and_then(|m| m.argument_list()) else { return 0 };
            let said: Value = serde_json::from_str(&CefString::from(&args.string(0)).to_string()).unwrap_or_default();
            unsafe { heard(self.id, &said) };
            1
        }
    }
}

wrap_life_span_handler! {
    struct Life { id: u64 }

    impl LifeSpanHandler {
        #[allow(clippy::too_many_arguments)]
        fn on_before_popup(
            &self,
            _browser: Option<&mut Browser>,
            _frame: Option<&mut Frame>,
            _popup_id: i32,
            target_url: Option<&CefString>,
            _target_frame_name: Option<&CefString>,
            _target_disposition: WindowOpenDisposition,
            _user_gesture: i32,
            _popup_features: Option<&PopupFeatures>,
            _window_info: Option<&mut WindowInfo>,
            _client: Option<&mut Option<Client>>,
            _settings: Option<&mut BrowserSettings>,
            _extra_info: Option<&mut Option<DictionaryValue>>,
            _no_javascript_access: Option<&mut i32>,
        ) -> i32 {
            // In a window of their own they ask for another one, for around the page. Chrome keeps that inside its window.
            let url = target_url.map(CefString::to_string).unwrap_or_default();
            if url.starts_with("http") {
                view::tell_valerie(self.id, json!({ "on": "open_tab", "url": url }));
            }
            1
        }

        fn on_after_created(&self, browser: Option<&mut Browser>) {
            let Some(b) = browser else { return full::made_tools() };
            full::stray(b);
            OPEN.with_borrow_mut(|o| o.insert(self.id, Tools { browser: b.clone(), view: None, docked: None, room: [0.0; 4], page: None }));
            post_task(ThreadId::UI, Some(&mut Find::new(self.id, 0)));
        }

        fn on_before_close(&self, browser: Option<&mut Browser>) {
            let Some(b) = browser else { return };
            full::stray_gone(b);
            let gone = OPEN.with_borrow_mut(|o| o.remove(&self.id));
            if let Some(t) = gone {
                if let Some((v, _)) = t.view {
                    unsafe { full::let_go(&v) };
                }
                if let Some(page) = t.page {
                    full::keep_room(&page, [0.0; 4]);
                }
            }
            unsafe { give_page([0.0; 4], self.id) };
            view::tell_valerie(self.id, json!({ "on": "devtools", "open": false }));
            if let Some(h) = view::browser(self.id).and_then(|b| b.host()) {
                h.set_focus(1);
            }
        }
    }
}

wrap_task! {
    struct Find { id: u64, tries: u32 }
    impl Task { fn execute(&self) { unsafe { find(self.id, self.tries) } } }
}

unsafe fn find(id: u64, tries: u32) {
    let Some(b) = OPEN.with_borrow(|o| o.get(&id).map(|t| t.browser.clone())) else { return full::made_tools() };
    let w = window_of(&b);
    let v = if w.is_null() { w } else { inside(msg_send![w, contentView], "WebContentsViewCocoa") };
    let (Some(v), Some(home)) = (Retained::retain(v), if v.is_null() { None } else { Retained::retain(msg_send![v, superview]) }) else {
        if tries < 300 {
            post_delayed_task(ThreadId::UI, Some(&mut Find::new(id, tries + 1)), 10);
        } else {
            full::made_tools();
        }
        return;
    };
    full::made_tools();
    let docked = OPEN.with_borrow_mut(|o| o.get_mut(&id).map(|t| (t.view = Some((v, home)), t.docked).1)).flatten();
    place(id, docked != Some(false));
}

/// Into the tab, behind the page, or into their own window.
unsafe fn place(id: u64, in_tab: bool) {
    let Some((b, Some((v, home)), room)) = OPEN.with_borrow(|o| o.get(&id).map(|t| (t.browser.clone(), t.view.clone(), t.room))) else { return };
    let w = window_of(&b);
    if in_tab {
        let Some(Some(parent)) = with(id, |p| p.parent.clone()) else { return };
        // In this order: a page whose window goes away stops drawing.
        full::put(Retained::as_ptr(&v).cast_mut(), &parent);
        full::hide(w);
        if let Some(page) = page_view(id) {
            let _: () = msg_send![&*parent, addSubview: &*page]; // over them
        }
        give_page(room, id);
    } else {
        full::let_go(&v);
        let _: () = msg_send![&*home, addSubview: &*v];
        let all: NSRect = msg_send![&*home, bounds];
        let _: () = msg_send![&*v, setFrame: all];
        give_page([0.0; 4], id);
        full::unhide(w);
    }
}

unsafe fn heard(id: u64, said: &Value) {
    if let Some(docked) = said["docked"].as_bool() {
        let before = OPEN.with_borrow_mut(|o| o.get_mut(&id).map(|t| (t.docked.replace(docked), t.view.is_some())));
        // The first time they're in the tab already.
        if let Some((before, true)) = before {
            if before.unwrap_or(true) != docked {
                place(id, docked);
            }
        }
        if docked {
            focus(id);
        }
        view::tell_valerie(id, json!({ "on": "devtools", "open": true, "docked": docked }));
    }
    let n = |i: usize| said["page"][i].as_f64();
    if let (Some(x), Some(y), Some(w), Some(h), true) = (n(0), n(1), n(2), n(3), docked(id)) {
        let Some(tools) = OPEN.with_borrow(|o| o.get(&id).and_then(|t| Some(t.view.as_ref()?.0.clone()))) else { return };
        let all: NSRect = msg_send![&*tools, frame];
        let room = [x, y, all.size.width - x - w, all.size.height - y - h].map(|r| r.max(0.0));
        OPEN.with_borrow_mut(|o| o.get_mut(&id).into_iter().for_each(|t| t.room = room));
        give_page(room, id);
    }
}

/// The page's own view in Valerie's.
fn page_view(id: u64) -> Option<Retained<AnyObject>> {
    let (b, parent, in_full) = with(id, |v| Some((v.browser.clone()?, v.parent.clone()?, v.full))).flatten()?;
    if !in_full {
        return unsafe { Retained::retain(b.host()?.window_handle() as This) };
    }
    let tools = OPEN.with_borrow(|o| o.get(&id).and_then(|t| t.view.as_ref().map(|(v, _)| Retained::as_ptr(v))));
    unsafe {
        let all: This = msg_send![&*parent, subviews];
        let n: usize = msg_send![all, count];
        let page = (0..n).map(|i| -> This { msg_send![all, objectAtIndex: i] }).find(|v| Some(v.cast_const()) != tools && (**v).class().name().to_string_lossy().contains("WebContentsViewCocoa"))?;
        Retained::retain(page)
    }
}

unsafe fn give_page(room: [f64; 4], id: u64) {
    let (Some(page), Some(Some(parent))) = (page_view(id), with(id, |v| v.parent.clone())) else { return };
    full::keep_room(&page, room);
    OPEN.with_borrow_mut(|o| o.get_mut(&id).into_iter().for_each(|t| t.page = Some(page.clone())));
    let _: () = msg_send![&*page, setFrame: full::area(&page, &parent)];
}
