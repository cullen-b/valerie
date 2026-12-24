//! When an agent's click, typing or key press is over: as soon as the page has reacted to it, not after a fixed wait
//! (mcp.quick_actions). WebKit says which requests the page has under way, without the page being able to tell.

/// What an action does, which says what to expect of the page.
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Kind {
    /// A click, a key press, a form sent: something should happen.
    Act,
    /// Words put in a field: often nothing else happens.
    Typing,
    /// A form's field with more to come: the next one waits for its own field.
    TypingOn,
}

/// The page a moment after the action.
#[derive(Default, Debug)]
pub struct Page {
    pub ready: bool,
    /// Loading, by the browser's own account (it knows before the old page does).
    pub loading: bool,
    /// A spinner or progress bar shows.
    pub busy: bool,
    pub title_pending: bool,
    /// A short timer or a frame that the action started is still to come.
    pub timers: bool,
    /// Another page than the one acted on.
    pub fresh: bool,
    /// The cursor is in a search or suggestion field, which waits for you to stop typing.
    pub suggests: bool,
    /// Milliseconds since the page last changed (or the action).
    pub quiet: f64,
    /// Whether anything changed since the action.
    pub changed: bool,
}

/// Requests since the action began. None where the browser can't say.
#[derive(Clone, Copy, Debug)]
pub struct Requests {
    pub started: u64,
    pub running: u64,
    /// Milliseconds since the last one ended.
    pub idle: f64,
}

/// How long a request may keep an action waiting: some never end (live updates).
const REQUEST_MAX: f64 = 2500.0;
/// A page whose timers start new ones all the time isn't waited out either.
const TIMER_MAX: f64 = 900.0;
/// This long without a change or a request, and what the action started is done. A chain of them (a request, then what it
/// draws, then the next) has shorter gaps.
const CALM: f64 = 60.0;
/// A page that never stops changing (a ticker, a video's clock) isn't waited out.
const RESTLESS_MAX: f64 = 1500.0;

/// Whether the page has reacted, `since` milliseconds after the action.
pub fn over(kind: Kind, page: &Page, requests: Option<Requests>, since: f64) -> bool {
    if !page.ready || page.loading || page.busy || page.title_pending {
        return false;
    }
    if page.fresh {
        return page.quiet >= 120.0 || since >= RESTLESS_MAX;
    }
    if kind == Kind::TypingOn && !page.suggests {
        return true;
    }
    if requests.is_some_and(|r| r.running > 0) && since < REQUEST_MAX {
        return false;
    }
    if page.timers && since < TIMER_MAX {
        return false;
    }
    let settled = page.quiet >= RESTLESS_MAX || since >= RESTLESS_MAX;
    // Suggestions come a moment after the last key.
    if kind != Kind::Act && page.suggests {
        return settled || (since >= 350.0 && page.quiet >= 100.0 && requests.is_none_or(|r| r.started == 0 || r.idle >= 100.0));
    }
    let asked = requests.is_some_and(|r| r.started > 0);
    if !page.changed && !asked {
        // Nothing yet: normal for typing; after a click it may still be coming.
        return since >= if kind == Kind::Act { 300.0 } else { 25.0 };
    }
    // Without word on requests, the page's silence has to be longer to mean anything.
    let calm = if requests.is_some() || kind != Kind::Act { CALM } else { 300.0 };
    settled || (page.quiet >= calm && requests.is_none_or(|r| r.started == 0 || r.idle >= CALM))
}

/// Whether an action's error may be because the page is still drawing what it needs.
pub fn not_there_yet(error: &str) -> bool {
    ["nothing clickable says", "no element matches", "is disabled, so "].iter().any(|s| error.contains(s))
}

#[cfg(target_os = "macos")]
pub use mac::{begin, end, now};

#[cfg(target_os = "macos")]
mod mac {
    use super::Requests;
    use objc2::rc::{Retained, Weak};
    use objc2::runtime::{AnyObject, NSObject, NSObjectProtocol};
    use objc2::{define_class, msg_send, sel, DefinedClass, MainThreadMarker, MainThreadOnly};
    use std::cell::{Cell, RefCell};
    use std::collections::HashSet;
    use std::time::Instant;
    use wry::{WebView, WebViewExtMacOS};

    pub struct Seen {
        running: RefCell<HashSet<u64>>,
        started: Cell<u64>,
        ended: Cell<Option<Instant>>,
    }

    /// _WKResourceLoadInfoResourceType: what can change the page's words and controls (a document in a frame, fetch,
    /// script, style sheet, XMLHttpRequest). Not pictures, media, fonts or the page's reports home.
    fn counts(kind: isize) -> bool {
        matches!(kind, 3 | 5 | 10 | 11 | 12)
    }

    define_class!(
        #[unsafe(super(NSObject))]
        #[thread_kind = MainThreadOnly]
        #[name = "ValerieRequestWatch"]
        #[ivars = Seen]
        struct Watch;

        impl Watch {
            #[unsafe(method(webView:resourceLoad:didSendRequest:))]
            fn sent(&self, _view: *mut AnyObject, load: *mut AnyObject, _request: *mut AnyObject) {
                let (id, kind): (u64, isize) = unsafe { (msg_send![load, resourceLoadID], msg_send![load, resourceType]) };
                if counts(kind) && self.ivars().running.borrow_mut().insert(id) {
                    self.ivars().started.set(self.ivars().started.get() + 1);
                }
            }

            #[unsafe(method(webView:resourceLoad:didCompleteWithError:response:))]
            fn ended(&self, _view: *mut AnyObject, load: *mut AnyObject, _error: *mut AnyObject, _response: *mut AnyObject) {
                let id: u64 = unsafe { msg_send![load, resourceLoadID] };
                if self.ivars().running.borrow_mut().remove(&id) {
                    self.ivars().ended.set(Some(Instant::now()));
                }
            }
        }

        unsafe impl NSObjectProtocol for Watch {}
    );

    thread_local! {
        static WATCHING: RefCell<Vec<(Weak<AnyObject>, Retained<Watch>)>> = const { RefCell::new(Vec::new()) };
    }

    fn view(wv: &WebView) -> Option<Retained<AnyObject>> {
        let v = wv.webview();
        let v = unsafe { Retained::retain(Retained::as_ptr(&v) as *mut AnyObject) }?;
        // WebKit's own interface for this may go one day, and a Chromium page has none.
        let can: bool = unsafe { msg_send![&*v, respondsToSelector: sel!(_setResourceLoadDelegate:)] };
        can.then_some(v)
    }

    fn drop_watch(v: &Retained<AnyObject>) {
        WATCHING.with_borrow_mut(|w| w.retain(|(x, _)| x.load().is_some_and(|x| !std::ptr::eq(&*x, &**v))));
    }

    /// Start counting a page's requests afresh.
    pub fn begin(wv: &WebView) {
        let (Some(v), Some(mtm)) = (view(wv), MainThreadMarker::new()) else { return };
        let watch = Watch::alloc(mtm).set_ivars(Seen { running: RefCell::default(), started: Cell::new(0), ended: Cell::new(None) });
        let watch: Retained<Watch> = unsafe { msg_send![super(watch), init] };
        let _: () = unsafe { msg_send![&*v, _setResourceLoadDelegate: &*watch] };
        drop_watch(&v);
        WATCHING.with_borrow_mut(|w| w.push((Weak::from_retained(&v), watch)));
    }

    /// The requests since `begin`, and whether the browser is loading a page there. None: it can't say.
    pub fn now(wv: &WebView) -> Option<(Requests, bool)> {
        let v = view(wv)?;
        let loading: bool = unsafe { msg_send![&*v, isLoading] };
        WATCHING.with_borrow(|w| {
            let (_, watch) = w.iter().find(|(x, _)| x.load().is_some_and(|x| std::ptr::eq(&*x, &*v)))?;
            let s = watch.ivars();
            let idle = s.ended.get().map_or(f64::MAX, |t| t.elapsed().as_secs_f64() * 1000.0);
            Some((Requests { started: s.started.get(), running: s.running.borrow().len() as u64, idle }, loading))
        })
    }

    pub fn end(wv: &WebView) {
        let Some(v) = view(wv) else { return };
        let _: () = unsafe { msg_send![&*v, _setResourceLoadDelegate: std::ptr::null_mut::<AnyObject>()] };
        drop_watch(&v);
    }
}

#[cfg(not(target_os = "macos"))]
pub fn begin(_wv: &wry::WebView) {}
#[cfg(not(target_os = "macos"))]
pub fn now(_wv: &wry::WebView) -> Option<(Requests, bool)> {
    None
}
#[cfg(not(target_os = "macos"))]
pub fn end(_wv: &wry::WebView) {}

#[cfg(test)]
mod tests {
    use super::*;

    fn still() -> Page {
        Page { ready: true, quiet: 10_000.0, ..Page::default() }
    }
    const NONE: Option<Requests> = Some(Requests { started: 0, running: 0, idle: f64::MAX });

    #[test]
    fn typing_that_changes_nothing_is_over_at_once() {
        assert!(over(Kind::Typing, &still(), NONE, 30.0));
        assert!(over(Kind::TypingOn, &still(), None, 0.0));
        // A search box asks a moment after the last key.
        let search = Page { suggests: true, quiet: 200.0, ..still() };
        assert!(!over(Kind::Typing, &search, NONE, 200.0) && !over(Kind::TypingOn, &search, NONE, 200.0));
        assert!(over(Kind::Typing, &search, NONE, 360.0));
    }

    #[test]
    fn a_click_waits_for_what_it_started() {
        let changed = |quiet| Page { changed: true, quiet, ..still() };
        // Seen to work: go on once it's calm.
        assert!(!over(Kind::Act, &changed(40.0), NONE, 60.0) && over(Kind::Act, &changed(110.0), NONE, 130.0));
        // Nothing yet: it may still be coming.
        assert!(!over(Kind::Act, &still(), NONE, 150.0) && over(Kind::Act, &still(), NONE, 310.0));
        // A request under way, then its answer being drawn.
        let asking = Some(Requests { started: 1, running: 1, idle: f64::MAX });
        assert!(!over(Kind::Act, &changed(900.0), asking, 1000.0) && over(Kind::Act, &changed(2600.0), asking, 2600.0));
        let answered = |idle| Some(Requests { started: 1, running: 0, idle });
        assert!(!over(Kind::Act, &changed(900.0), answered(20.0), 1000.0) && over(Kind::Act, &changed(110.0), answered(120.0), 1000.0));
        // A menu that opens after a moment, and a page that is never done.
        let later = Page { timers: true, ..changed(110.0) };
        assert!(!over(Kind::Act, &later, NONE, 200.0) && over(Kind::Act, &later, NONE, 950.0) && over(Kind::TypingOn, &later, NONE, 5.0));
        // Without word on requests, as before.
        assert!(!over(Kind::Act, &changed(200.0), None, 250.0) && over(Kind::Act, &changed(310.0), None, 350.0));
    }

    #[test]
    fn a_page_that_loads_or_shows_a_spinner_isnt_ready() {
        for p in [Page { ready: false, ..still() }, Page { loading: true, ..still() }, Page { busy: true, ..still() }, Page { title_pending: true, ..still() }] {
            assert!(!over(Kind::Act, &p, NONE, 3000.0) && !over(Kind::TypingOn, &p, NONE, 3000.0), "{p:?}");
        }
        let fresh = |quiet| Page { fresh: true, quiet, ..still() };
        assert!(!over(Kind::Act, &fresh(50.0), NONE, 500.0) && over(Kind::Act, &fresh(130.0), NONE, 500.0));
        // A page that never stops changing.
        assert!(over(Kind::Act, &fresh(5.0), NONE, 1600.0) && over(Kind::Act, &Page { changed: true, quiet: 5.0, ..still() }, NONE, 1600.0));
    }

    #[test]
    fn only_a_missing_control_is_worth_another_look() {
        assert!(not_there_yet("page error: nothing clickable says “Save” (snapshot lists what there is)"));
        assert!(!not_there_yet("page error: 2 things say “Save”: …") && !not_there_yet("page error: the control that was ab isn't on the page any more"));
    }
}
//! When an agent's click, typing or key press is over: as soon as the page has reacted to it, not after a fixed wait
//! (mcp.quick_actions). WebKit says which requests the page has under way, without the page being able to tell.

/// What an action does, which says what to expect of the page.
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Kind {
    /// A click, a key press, a form sent: something should happen.
    Act,
    /// Words put in a field: often nothing else happens.
    Typing,
    /// A form's field with more to come: the next one waits for its own field.
    TypingOn,
}

/// The page a moment after the action.
#[derive(Default, Debug)]
pub struct Page {
    pub ready: bool,
    /// Loading, by the browser's own account (it knows before the old page does).
    pub loading: bool,
    /// A spinner or progress bar shows.
    pub busy: bool,
    pub title_pending: bool,
    /// Another page than the one acted on.
    pub fresh: bool,
    /// The cursor is in a search or suggestion field, which waits for you to stop typing.
    pub suggests: bool,
    /// Milliseconds since the page last changed (or the action).
    pub quiet: f64,
    /// Whether anything changed since the action.
    pub changed: bool,
}

/// Requests since the action began. None where the browser can't say.
#[derive(Clone, Copy, Debug)]
pub struct Requests {
    pub started: u64,
    pub running: u64,
    /// Milliseconds since the last one ended.
    pub idle: f64,
}

/// How long a request may keep an action waiting: some never end (live updates).
const REQUEST_MAX: f64 = 2500.0;
/// A page whose timers start new ones all the time isn't waited out either.
const TIMER_MAX: f64 = 900.0;
/// This long without a change or a request, and what the action started is done. A chain of them (a request, then what it
/// draws, then the next) has shorter gaps.
const CALM: f64 = 60.0;
/// A page that never stops changing (a ticker, a video's clock) isn't waited out.
const RESTLESS_MAX: f64 = 1500.0;

/// Whether the page has reacted, `since` milliseconds after the action.
pub fn over(kind: Kind, page: &Page, requests: Option<Requests>, since: f64) -> bool {
    if !page.ready || page.loading || page.busy || page.title_pending {
        return false;
    }
    if page.fresh {
        return page.quiet >= 120.0 || since >= RESTLESS_MAX;
    }
    if kind == Kind::TypingOn && !page.suggests {
        return true;
    }
    if requests.is_some_and(|r| r.running > 0) && since < REQUEST_MAX {
        return false;
    }
    if page.timers && since < TIMER_MAX {
        return false;
    }
    let settled = page.quiet >= RESTLESS_MAX || since >= RESTLESS_MAX;
    // Suggestions come a moment after the last key.
    if kind != Kind::Act && page.suggests {
        return settled || (since >= 350.0 && page.quiet >= 100.0 && requests.is_none_or(|r| r.started == 0 || r.idle >= 100.0));
    }
    let asked = requests.is_some_and(|r| r.started > 0);
    if !page.changed && !asked {
        // Nothing yet: normal for typing; after a click it may still be coming.
        return since >= if kind == Kind::Act { 300.0 } else { 25.0 };
    }
    // Without word on requests, the page's silence has to be longer to mean anything.
    let calm = if requests.is_some() || kind != Kind::Act { CALM } else { 300.0 };
    settled || (page.quiet >= calm && requests.is_none_or(|r| r.started == 0 || r.idle >= CALM))
}

/// Whether an action's error may be because the page is still drawing what it needs.
pub fn not_there_yet(error: &str) -> bool {
    ["nothing clickable says", "no element matches", "is disabled, so "].iter().any(|s| error.contains(s))
}

#[cfg(target_os = "macos")]
pub use mac::{begin, end, now};

#[cfg(target_os = "macos")]
mod mac {
    use super::Requests;
    use objc2::rc::{Retained, Weak};
    use objc2::runtime::{AnyObject, NSObject, NSObjectProtocol};
    use objc2::{define_class, msg_send, sel, DefinedClass, MainThreadMarker, MainThreadOnly};
    use std::cell::{Cell, RefCell};
    use std::collections::HashSet;
    use std::time::Instant;
    use wry::{WebView, WebViewExtMacOS};

    pub struct Seen {
        running: RefCell<HashSet<u64>>,
        started: Cell<u64>,
        ended: Cell<Option<Instant>>,
    }

    /// _WKResourceLoadInfoResourceType: what can change the page's words and controls (a document in a frame, fetch,
    /// script, style sheet, XMLHttpRequest). Not pictures, media, fonts or the page's reports home.
    fn counts(kind: isize) -> bool {
        matches!(kind, 3 | 5 | 10 | 11 | 12)
    }

    define_class!(
        #[unsafe(super(NSObject))]
        #[thread_kind = MainThreadOnly]
        #[name = "ValerieRequestWatch"]
        #[ivars = Seen]
        struct Watch;

        impl Watch {
            #[unsafe(method(webView:resourceLoad:didSendRequest:))]
            fn sent(&self, _view: *mut AnyObject, load: *mut AnyObject, _request: *mut AnyObject) {
                let (id, kind): (u64, isize) = unsafe { (msg_send![load, resourceLoadID], msg_send![load, resourceType]) };
                if counts(kind) && self.ivars().running.borrow_mut().insert(id) {
                    self.ivars().started.set(self.ivars().started.get() + 1);
                }
            }

            #[unsafe(method(webView:resourceLoad:didCompleteWithError:response:))]
            fn ended(&self, _view: *mut AnyObject, load: *mut AnyObject, _error: *mut AnyObject, _response: *mut AnyObject) {
                let id: u64 = unsafe { msg_send![load, resourceLoadID] };
                if self.ivars().running.borrow_mut().remove(&id) {
                    self.ivars().ended.set(Some(Instant::now()));
                }
            }
        }

        unsafe impl NSObjectProtocol for Watch {}
    );

    thread_local! {
        static WATCHING: RefCell<Vec<(Weak<AnyObject>, Retained<Watch>)>> = const { RefCell::new(Vec::new()) };
    }

    fn view(wv: &WebView) -> Option<Retained<AnyObject>> {
        let v = wv.webview();
        let v = unsafe { Retained::retain(Retained::as_ptr(&v) as *mut AnyObject) }?;
        // WebKit's own interface for this may go one day, and a Chromium page has none.
        let can: bool = unsafe { msg_send![&*v, respondsToSelector: sel!(_setResourceLoadDelegate:)] };
        can.then_some(v)
    }

    fn drop_watch(v: &Retained<AnyObject>) {
        WATCHING.with_borrow_mut(|w| w.retain(|(x, _)| x.load().is_some_and(|x| !std::ptr::eq(&*x, &**v))));
    }

    /// Start counting a page's requests afresh.
    pub fn begin(wv: &WebView) {
        let (Some(v), Some(mtm)) = (view(wv), MainThreadMarker::new()) else { return };
        let watch = Watch::alloc(mtm).set_ivars(Seen { running: RefCell::default(), started: Cell::new(0), ended: Cell::new(None) });
        let watch: Retained<Watch> = unsafe { msg_send![super(watch), init] };
        let _: () = unsafe { msg_send![&*v, _setResourceLoadDelegate: &*watch] };
        drop_watch(&v);
        WATCHING.with_borrow_mut(|w| w.push((Weak::from_retained(&v), watch)));
    }

    /// The requests since `begin`, and whether the browser is loading a page there. None: it can't say.
    pub fn now(wv: &WebView) -> Option<(Requests, bool)> {
        let v = view(wv)?;
        let loading: bool = unsafe { msg_send![&*v, isLoading] };
        WATCHING.with_borrow(|w| {
            let (_, watch) = w.iter().find(|(x, _)| x.load().is_some_and(|x| std::ptr::eq(&*x, &*v)))?;
            let s = watch.ivars();
            let idle = s.ended.get().map_or(f64::MAX, |t| t.elapsed().as_secs_f64() * 1000.0);
            Some((Requests { started: s.started.get(), running: s.running.borrow().len() as u64, idle }, loading))
        })
    }

    pub fn end(wv: &WebView) {
        let Some(v) = view(wv) else { return };
        let _: () = unsafe { msg_send![&*v, _setResourceLoadDelegate: std::ptr::null_mut::<AnyObject>()] };
        drop_watch(&v);
    }
}

#[cfg(not(target_os = "macos"))]
pub fn begin(_wv: &wry::WebView) {}
#[cfg(not(target_os = "macos"))]
pub fn now(_wv: &wry::WebView) -> Option<(Requests, bool)> {
    None
}
#[cfg(not(target_os = "macos"))]
pub fn end(_wv: &wry::WebView) {}

#[cfg(test)]
mod tests {
    use super::*;

    fn still() -> Page {
        Page { ready: true, quiet: 10_000.0, ..Page::default() }
    }
    const NONE: Option<Requests> = Some(Requests { started: 0, running: 0, idle: f64::MAX });

    #[test]
    fn typing_that_changes_nothing_is_over_at_once() {
        assert!(over(Kind::Typing, &still(), NONE, 30.0));
        assert!(over(Kind::TypingOn, &still(), None, 0.0));
        // A search box asks a moment after the last key.
        let search = Page { suggests: true, quiet: 200.0, ..still() };
        assert!(!over(Kind::Typing, &search, NONE, 200.0) && !over(Kind::TypingOn, &search, NONE, 200.0));
        assert!(over(Kind::Typing, &search, NONE, 360.0));
    }

    #[test]
    fn a_click_waits_for_what_it_started() {
        let changed = |quiet| Page { changed: true, quiet, ..still() };
        // Seen to work: go on once it's calm.
        assert!(!over(Kind::Act, &changed(40.0), NONE, 60.0) && over(Kind::Act, &changed(110.0), NONE, 130.0));
        // Nothing yet: it may still be coming.
        assert!(!over(Kind::Act, &still(), NONE, 150.0) && over(Kind::Act, &still(), NONE, 310.0));
        // A request under way, then its answer being drawn.
        let asking = Some(Requests { started: 1, running: 1, idle: f64::MAX });
        assert!(!over(Kind::Act, &changed(900.0), asking, 1000.0) && over(Kind::Act, &changed(2600.0), asking, 2600.0));
        let answered = |idle| Some(Requests { started: 1, running: 0, idle });
        assert!(!over(Kind::Act, &changed(900.0), answered(20.0), 1000.0) && over(Kind::Act, &changed(110.0), answered(120.0), 1000.0));
        // A menu that opens after a moment, and a page that is never done.
        let later = Page { timers: true, ..changed(110.0) };
        assert!(!over(Kind::Act, &later, NONE, 200.0) && over(Kind::Act, &later, NONE, 950.0) && over(Kind::TypingOn, &later, NONE, 5.0));
        // Without word on requests, as before.
        assert!(!over(Kind::Act, &changed(200.0), None, 250.0) && over(Kind::Act, &changed(310.0), None, 350.0));
    }

    #[test]
    fn a_page_that_loads_or_shows_a_spinner_isnt_ready() {
        for p in [Page { ready: false, ..still() }, Page { loading: true, ..still() }, Page { busy: true, ..still() }, Page { title_pending: true, ..still() }] {
            assert!(!over(Kind::Act, &p, NONE, 3000.0) && !over(Kind::TypingOn, &p, NONE, 3000.0), "{p:?}");
        }
        let fresh = |quiet| Page { fresh: true, quiet, ..still() };
        assert!(!over(Kind::Act, &fresh(50.0), NONE, 500.0) && over(Kind::Act, &fresh(130.0), NONE, 500.0));
        // A page that never stops changing.
        assert!(over(Kind::Act, &fresh(5.0), NONE, 1600.0) && over(Kind::Act, &Page { changed: true, quiet: 5.0, ..still() }, NONE, 1600.0));
    }

    #[test]
    fn only_a_missing_control_is_worth_another_look() {
        assert!(not_there_yet("page error: nothing clickable says “Save” (snapshot lists what there is)"));
        assert!(!not_there_yet("page error: 2 things say “Save”: …") && !not_there_yet("page error: the control that was ab isn't on the page any more"));
    }
}
