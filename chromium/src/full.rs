//! Pages in Chromium's full browser ("Chrome style"), the only kind that runs extensions. It insists on a browser window around
//! each page. Those never show: the page's own view moves from there into Valerie's window. An extension's button is pressed in
//! the unseen window, and its popup opens beside Valerie's.
use crate::view::{self, with};
use cef::*;
use objc2::ffi::{class_addMethod, class_replaceMethod, objc_getAssociatedObject, objc_setAssociatedObject, OBJC_ASSOCIATION_ASSIGN, OBJC_ASSOCIATION_RETAIN_NONATOMIC};
use objc2::rc::Retained;
use objc2::runtime::{AnyClass, AnyObject, Bool, Imp, Sel};
use objc2::{class, msg_send, sel};
use objc2_foundation::{NSPoint, NSRect, NSSize, NSString};
use serde_json::{json, Value};
use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicPtr, Ordering::Relaxed};

type This = *mut AnyObject;

static ON: AtomicBool = AtomicBool::new(false);
/// Whether extensions may start the desktop apps they belong to.
static NATIVE_APPS: AtomicBool = AtomicBool::new(true);
static OURS: u8 = 0;
/// What WebContentsViewCocoa did for setFrameSize: before `keep_pages_in_place`.
static SET_SIZE: AtomicPtr<()> = AtomicPtr::new(std::ptr::null_mut());
static PARENT: u8 = 0;

thread_local! {
    /// Browsers asked for whose window may still turn up.
    static MAKING: Cell<usize> = const { Cell::new(0) };
    static TOOLS: Cell<usize> = const { Cell::new(0) };
    /// Around pages with DevTools in their tab, by the page's view.
    static ROOM: RefCell<HashMap<*const AnyObject, [f64; 4]>> = RefCell::new(HashMap::new());
    /// The page in front, for extensions that ask for the active tab.
    static FRONT: Cell<Option<u64>> = const { Cell::new(None) };
    /// The extensions' ids, in the order of their buttons.
    static EXTENSIONS: RefCell<Vec<String>> = const { RefCell::new(Vec::new()) };
    static POPUP: RefCell<Option<Popup>> = const { RefCell::new(None) };
    /// Browsers that Chromium made by itself, and whether Valerie took over their page. Chromium can't end while one is open.
    static STRAYS: RefCell<Vec<(Browser, bool)>> = const { RefCell::new(Vec::new()) };
}

struct Popup {
    extension: String,
    window: Retained<AnyObject>,
}

/// Whether this run has extensions, and so uses the full browser.
pub fn on() -> bool {
    ON.load(Relaxed)
}

pub fn close_strays() {
    for (b, _) in STRAYS.with_borrow(|s| s.clone()) {
        if let Some(h) = b.host() {
            h.close_browser(1);
        }
    }
}

pub fn strays() -> usize {
    STRAYS.with_borrow(Vec::len)
}

pub fn forget() {
    STRAYS.take();
    POPUP.take();
    FRONT.set(None);
}

/// From the start's `extensions`: for each its id and folder.
pub fn start(config: &Value) {
    EXTENSIONS.set(config["extensions"].as_array().into_iter().flatten().filter_map(|e| Some(e["id"].as_str()?.to_string())).collect());
    NATIVE_APPS.store(config["native_apps"] != false, Relaxed);
    ON.store(config["extensions"].as_array().is_some_and(|a| !a.is_empty()), Relaxed);
}

pub fn switches(config: &Value) -> Option<String> {
    let all: Vec<&str> = config["extensions"].as_array()?.iter().filter_map(|e| e["folder"].as_str()).collect();
    (!all.is_empty()).then(|| all.join(","))
}

/// Sets a profile up before its first page: the full browser's own features are off where Valerie has them in another form,
/// or where they'd open something in the unseen window. False while Chromium is still reading the profile.
pub fn settled(profile: &str, context: Option<&RequestContext>) -> bool {
    thread_local!(static DONE: RefCell<Vec<String>> = const { RefCell::new(Vec::new()) });
    let Some(c) = context else { return true };
    if DONE.with_borrow(|d| d.iter().any(|p| p == profile)) {
        return true;
    }
    // Every extension has its button in the toolbar, in this order: that's how `press` finds one.
    let list = list_value_create();
    if let (Some(l), Some(mut v)) = (&list, value_create()) {
        for (i, id) in EXTENSIONS.with_borrow(|e| e.clone()).iter().enumerate() {
            l.set_string(i, Some(&id.as_str().into()));
        }
        v.set_list(list.clone().as_mut());
        if !set(c, "extensions.pinned_extensions", &mut v) {
            return false;
        }
    }
    if !NATIVE_APPS.load(Relaxed) {
        let all = list_value_create();
        if let (Some(l), Some(mut v)) = (&all, value_create()) {
            l.set_string(0, Some(&"*".into()));
            v.set_list(all.clone().as_mut());
            set(c, "native_messaging.blocklist", &mut v);
        }
    }
    for name in [
        "credentials_enable_service", "credentials_enable_autosignin", "autofill.profile_enabled", "autofill.credit_card_enabled", "translate.enabled", "search.suggest_enabled",
        "safebrowsing.enabled", "signin.allowed_on_next_startup",
    ] {
        if let Some(mut v) = value_create() {
            v.set_bool(0);
            set(c, name, &mut v);
        }
    }
    DONE.with_borrow_mut(|d| d.push(profile.to_string()));
    true
}

/// Chrome opens DevTools at 640 × 640 the first time, which hides most of its tabs. Afterwards it remembers what you made of it.
pub fn roomy_devtools(c: &RequestContext) {
    let (name, app) = ("browser.app_window_placement", "DevToolsApp");
    let placed = c.preference(Some(&name.into())).and_then(|v| v.dictionary()).and_then(|d| d.copy(0)).or_else(dictionary_value_create);
    let (Some(mut placed), Some(mut place), Some(mut v)) = (placed, dictionary_value_create(), value_create()) else { return };
    if placed.has_key(Some(&app.into())) != 0 {
        return;
    }
    let on: NSRect = unsafe {
        let screen: This = msg_send![class!(NSScreen), mainScreen];
        msg_send![screen, visibleFrame]
    };
    let (w, h) = (on.size.width.min(1200.0), on.size.height.min(800.0));
    let (left, top) = ((on.size.width - w) / 2.0, (on.size.height - h) / 2.0);
    for (side, at) in [("left", left), ("top", top), ("right", left + w), ("bottom", top + h)] {
        place.set_int(Some(&side.into()), at as i32);
    }
    place.set_bool(Some(&"maximized".into()), 0);
    placed.set_dictionary(Some(&app.into()), Some(&mut place));
    v.set_dictionary(Some(&mut placed));
    set(c, name, &mut v);
}

fn set(c: &RequestContext, name: &str, v: &mut cef::Value) -> bool {
    let name: CefString = name.into();
    // Not a `default()` one: without a place for the reason, Chromium does nothing.
    c.can_set_preference(Some(&name)) != 0 && c.set_preference(Some(&name), Some(v), Some(&mut CefString::from(""))) != 0
}

// ---------------------------------------------------------------- the windows that never show

unsafe fn is_ours(w: This) -> bool {
    !w.is_null() && !objc_getAssociatedObject(w, (&raw const OURS).cast()).is_null()
}

unsafe fn unseen(w: This) -> bool {
    let titled = || { let style: usize = msg_send![w, styleMask]; style & 1 != 0 };
    is_ours(w) || (MAKING.get() > 0 && (*w).class().name() == c"BrowserNativeWidgetWindow") || (TOOLS.get() > 0 && titled())
}

thread_local! {
    /// What these did in Chromium's windows before `keep_windows_unseen`.
    static WAS: RefCell<HashMap<Sel, Imp>> = RefCell::new(HashMap::new());
}

unsafe extern "C-unwind" fn order(this: This, cmd: Sel, how: isize, other: isize) {
    if let Some(f) = WAS.with_borrow(|w| w.get(&cmd).copied()).filter(|_| how == 0 || !unseen(this)) {
        let f: unsafe extern "C-unwind" fn(This, Sel, isize, isize) = std::mem::transmute(f);
        f(this, cmd, how, other);
    }
}

unsafe extern "C-unwind" fn show(this: This, cmd: Sel, sender: This) {
    if let Some(f) = WAS.with_borrow(|w| w.get(&cmd).copied()).filter(|_| !unseen(this)) {
        let f: unsafe extern "C-unwind" fn(This, Sel, This) = std::mem::transmute(f);
        f(this, cmd, sender);
    }
}

fn keep_windows_unseen() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| unsafe {
        let Some(c) = AnyClass::get(c"NativeWidgetMacNSWindow") else { return };
        let order: unsafe extern "C-unwind" fn(This, Sel, isize, isize) = order;
        let show: unsafe extern "C-unwind" fn(This, Sel, This) = show;
        let (order, show): (Imp, Imp) = (std::mem::transmute(order), std::mem::transmute(show));
        for (name, new, kinds) in [(sel!(orderWindow:relativeTo:), order, c"v@:qq"), (sel!(makeKeyAndOrderFront:), show, c"v@:@"), (sel!(orderFront:), show, c"v@:@"), (sel!(toggleFullScreen:), show, c"v@:@")] {
            let was = c.instance_method(name).expect("every window has it").implementation();
            WAS.with_borrow_mut(|w| w.insert(name, was));
            class_replaceMethod((c as *const AnyClass).cast_mut(), name, new, kinds.as_ptr());
        }
    });
}

/// For the call that makes a page: a window that comes of it stays unseen, until `made`.
pub fn window(bounds: &Rect) -> WindowInfo {
    keep_windows_unseen();
    MAKING.set(MAKING.get() + 1);
    WindowInfo { runtime_style: RuntimeStyle::CHROME, bounds: bounds.clone(), hidden: 1, ..Default::default() }
}

/// DevTools come in another kind of window.
pub fn making_tools() {
    keep_windows_unseen();
    TOOLS.set(TOOLS.get() + 1);
}

pub fn made_tools() {
    TOOLS.set(TOOLS.get().saturating_sub(1));
}

pub fn made() {
    MAKING.set(MAKING.get().saturating_sub(1));
}

pub fn window_of(b: &Browser) -> This {
    let handle = b.host().map(|h| h.window_handle() as This).unwrap_or(std::ptr::null_mut());
    if handle.is_null() { handle } else { unsafe { msg_send![handle, window] } }
}

pub unsafe fn inside(at: This, class: &str) -> This {
    if (*at).class().name().to_string_lossy().contains(class) {
        return at;
    }
    let all: This = msg_send![at, subviews];
    let n: usize = msg_send![all, count];
    (0..n).map(|i| inside(msg_send![all, objectAtIndex: i], class)).find(|v| !v.is_null()).unwrap_or(std::ptr::null_mut())
}

/// From now on this window never shows.
pub unsafe fn hide(w: This) {
    let mark: Retained<AnyObject> = msg_send![class!(NSObject), new];
    objc_setAssociatedObject(w, (&raw const OURS).cast(), Retained::as_ptr(&mark).cast_mut(), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    let _: () = msg_send![w, orderOut: std::ptr::null::<AnyObject>()];
    let _: () = msg_send![w, setExcludedFromWindowsMenu: true];
}

pub unsafe fn unhide(w: This) {
    objc_setAssociatedObject(w, (&raw const OURS).cast(), std::ptr::null_mut(), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    let _: () = msg_send![w, setExcludedFromWindowsMenu: false];
    let _: () = msg_send![w, makeKeyAndOrderFront: std::ptr::null::<AnyObject>()];
}

wrap_task! {
    struct Move { id: u64, tries: u32 }
    impl Task { fn execute(&self) { unsafe { move_page(self.id, self.tries) } } }
}

pub fn created(id: u64) {
    post_task(ThreadId::UI, Some(&mut Move::new(id, 0)));
}

unsafe fn move_page(id: u64, tries: u32) {
    let Some((Some(b), Some(parent))) = with(id, |v| (v.browser.clone(), v.parent.clone())) else { return made() };
    let w = window_of(&b);
    let v = if w.is_null() { w } else { inside(msg_send![w, contentView], "WebContentsViewCocoa") };
    if v.is_null() {
        if tries < 300 {
            post_delayed_task(ThreadId::UI, Some(&mut Move::new(id, tries + 1)), 10);
        } else {
            made();
            view::failed(id);
        }
        return;
    }
    hide(w);
    made();
    put(v, &parent);
    if FRONT.get() == Some(id) {
        front(id, &b, true);
    }
}

unsafe extern "C-unwind" fn set_size(this: This, cmd: Sel, mut size: NSSize) {
    let above: This = msg_send![this, superview];
    if !above.is_null() && above == objc_getAssociatedObject(this, (&raw const PARENT).cast()).cast_mut().cast() {
        size = area(&*this, &*above).size;
    }
    let was = SET_SIZE.load(Relaxed);
    if !was.is_null() {
        let was: unsafe extern "C-unwind" fn(This, Sel, NSSize) = std::mem::transmute(was);
        was(this, cmd, size);
    }
}

unsafe extern "C-unwind" fn set_origin(this: This, cmd: Sel, mut at: NSPoint) {
    let above: This = msg_send![this, superview];
    if !above.is_null() && above == objc_getAssociatedObject(this, (&raw const PARENT).cast()).cast_mut().cast() {
        at = area(&*this, &*above).origin;
    }
    let f: unsafe extern "C-unwind" fn(This, Sel, NSPoint) = std::mem::transmute(class!(NSView).instance_method(cmd).expect("NSView has it").implementation());
    f(this, cmd, at);
}

/// The unseen window hides its views as it goes. In Valerie's view the page shows when that does.
unsafe extern "C-unwind" fn set_hidden(this: This, cmd: Sel, hide: Bool) {
    let above: This = msg_send![this, superview];
    let ours = !above.is_null() && above == objc_getAssociatedObject(this, (&raw const PARENT).cast()).cast_mut().cast();
    let f: unsafe extern "C-unwind" fn(This, Sel, Bool) = std::mem::transmute(class!(NSView).instance_method(cmd).expect("NSView has it").implementation());
    f(this, cmd, Bool::new(hide.as_bool() && !ours));
}

/// Where a page's view goes in Valerie's: all of it, less the room that DevTools keep around the page.
pub unsafe fn area(v: &AnyObject, above: &AnyObject) -> NSRect {
    let all: NSRect = msg_send![above, bounds];
    let flipped: bool = msg_send![above, isFlipped];
    let [left, top, right, bottom] = ROOM.with_borrow(|m| m.get(&(v as *const AnyObject)).copied()).unwrap_or_default();
    let size = NSSize::new((all.size.width - left - right).max(0.0), (all.size.height - top - bottom).max(0.0));
    NSRect::new(NSPoint::new(left, if flipped { top } else { bottom }), size)
}

/// Leaves that much around a page: left, top, right, bottom.
pub fn keep_room(v: &AnyObject, room: [f64; 4]) {
    ROOM.with_borrow_mut(|m| if room == [0.0; 4] { m.remove(&(v as *const AnyObject)) } else { m.insert(v, room) });
}

/// Valerie's view gives this one up.
pub unsafe fn let_go(v: &AnyObject) {
    objc_setAssociatedObject((v as *const AnyObject).cast_mut(), (&raw const PARENT).cast(), std::ptr::null_mut(), OBJC_ASSOCIATION_ASSIGN);
    let _: () = msg_send![v, removeFromSuperview];
}

/// The unseen window still lays the page's view out as if it were inside. In Valerie's view it fills that, whatever it's told.
fn keep_pages_in_place(class: &AnyClass) {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| unsafe {
        let c = (class as *const AnyClass).cast_mut();
        let f: unsafe extern "C-unwind" fn(This, Sel, NSSize) = set_size;
        let was = class.instance_method(sel!(setFrameSize:)).expect("every view has it").implementation();
        SET_SIZE.store(was as *mut (), Relaxed);
        class_replaceMethod(c, sel!(setFrameSize:), std::mem::transmute(f), c"v@:{CGSize=dd}".as_ptr());
        let f: unsafe extern "C-unwind" fn(This, Sel, NSPoint) = set_origin;
        class_addMethod(c, sel!(setFrameOrigin:), std::mem::transmute(f), c"v@:{CGPoint=dd}".as_ptr());
        let f: unsafe extern "C-unwind" fn(This, Sel, Bool) = set_hidden;
        class_addMethod(c, sel!(setHidden:), std::mem::transmute(f), c"v@:B".as_ptr());
    });
}

pub unsafe fn put(v: This, parent: &AnyObject) {
    if let Some(c) = AnyClass::get(c"WebContentsViewCocoa") {
        keep_pages_in_place(c);
    }
    objc_setAssociatedObject(v, (&raw const PARENT).cast(), (parent as *const AnyObject).cast_mut().cast(), OBJC_ASSOCIATION_ASSIGN);
    let _keep = Retained::retain(v);
    let above: This = msg_send![v, superview];
    if !std::ptr::eq(above, parent) {
        let _: () = msg_send![v, removeFromSuperview];
        let _: () = msg_send![parent, addSubview: v];
    }
    let _: () = msg_send![v, setFrame: area(&*v, parent)];
    let _: () = msg_send![v, setHidden: false];
    let _: () = msg_send![v, setAutoresizingMask: 18usize]; // as wide and high as its parent
}

/// The unseen window laid itself out, or showed another tab for a moment, and may have taken the page's view back.
unsafe fn put_back(id: u64) {
    let Some((Some(b), Some(parent))) = with(id, |v| (v.browser.clone(), v.parent.clone())) else { return };
    let w = window_of(&b);
    let mut v = if w.is_null() { w } else { inside(msg_send![w, contentView], "WebContentsViewCocoa") };
    if v.is_null() {
        v = inside(Retained::as_ptr(&parent).cast_mut(), "WebContentsViewCocoa");
    }
    if !v.is_null() {
        put(v, &parent);
    }
}

/// Chromium hears which page is in front as if its unseen window were: extensions ask for the active tab.
pub fn front(id: u64, b: &Browser, on: bool) {
    unsafe {
        let tell = |w: This, on: bool| {
            if !is_ours(w) {
                return;
            }
            let d: This = msg_send![w, delegate];
            let note: This = msg_send![class!(NSNotification), notificationWithName: &*NSString::from_str("NSWindowDidBecomeKeyNotification"), object: w];
            if on { let _: () = msg_send![d, windowDidBecomeKey: note]; } else { let _: () = msg_send![d, windowDidResignKey: note]; }
        };
        if !on {
            return; // it stays the active tab while something of Valerie's has the keyboard
        }
        if let Some(before) = FRONT.replace(Some(id)).filter(|f| *f != id) {
            if let Some(b) = view::browser(before) {
                tell(window_of(&b), false);
            }
        }
        tell(window_of(b), true);
    }
}

// ---------------------------------------------------------------- an extension's button

wrap_task! {
    struct Step { id: u64, extension: String, x: f64, y: f64, windows: Vec<Retained<AnyObject>>, pressed: bool, tries: u32 }
    impl Task {
        fn execute(&self) {
            unsafe { step(self) }
        }
    }
}

/// Presses an extension's button for a page. Its popup opens with its top right corner at x, y on the screen.
pub fn press(id: u64, b: &Browser, extension: &str, x: f64, y: f64) {
    let open = POPUP.take();
    if let Some(p) = open {
        let showing: bool = unsafe { msg_send![&*p.window, isVisible] };
        if showing {
            let _: () = unsafe { msg_send![&*p.window, close] };
            if p.extension == extension {
                return;
            }
        }
    }
    front(id, b, true);
    let mut next = Step::new(id, extension.to_string(), x, y, windows(), false, 0);
    post_delayed_task(ThreadId::UI, Some(&mut next), 10);
}

fn windows() -> Vec<Retained<AnyObject>> {
    unsafe {
        let app: This = msg_send![class!(NSApplication), sharedApplication];
        let all: This = msg_send![app, windows];
        let n: usize = msg_send![all, count];
        (0..n).filter_map(|i| Retained::retain(msg_send![all, objectAtIndex: i])).collect()
    }
}

unsafe fn step(s: &Step) {
    let Some((Some(b), Some(parent))) = with(s.id, |v| (v.browser.clone(), v.parent.clone())) else { return };
    let w = window_of(&b);
    if w.is_null() {
        return;
    }
    // A window that doesn't show isn't laid out by itself, and Chromium opens the popup once the button is in its place.
    let mut frame: NSRect = msg_send![w, frame];
    frame.size.width += if s.tries % 2 == 0 { 1.0 } else { -1.0 };
    let _: () = msg_send![w, setFrame: frame, display: false];
    put_back(s.id);
    let mut pressed = s.pressed;
    if !pressed {
        let button = EXTENSIONS.with_borrow(|e| e.iter().position(|e| *e == s.extension).map(|n| extension_button(w, n, 0))).unwrap_or(std::ptr::null_mut());
        pressed = !button.is_null() && msg_send![button, accessibilityPerformPress];
    } else if let Some(popup) = windows().into_iter().find(|n| !s.windows.iter().any(|w| std::ptr::eq(&**w, &**n)) && !std::ptr::eq(&**n, w) && !inside(msg_send![&**n, contentView], "WebContentsViewCocoa").is_null()) {
        return open_popup(s, w, &parent, popup);
    }
    if s.tries < 200 {
        post_delayed_task(ThreadId::UI, Some(&mut Step::new(s.id, s.extension.clone(), s.x, s.y, s.windows.clone(), pressed, s.tries + 1)), 25);
    }
}

/// The button of the nth extension, in what the window tells screen readers. The one for all of them comes last.
unsafe fn extension_button(at: This, nth: usize, depth: usize) -> This {
    let children: This = msg_send![at, accessibilityChildren];
    if children.is_null() || depth > 14 {
        return std::ptr::null_mut();
    }
    let n: usize = msg_send![children, count];
    let all: Vec<This> = (0..n).map(|i| msg_send![children, objectAtIndex: i]).collect();
    let title = |e: This| -> String {
        let can: bool = msg_send![e, respondsToSelector: sel!(accessibilityTitle)];
        let t: *mut NSString = if can { msg_send![e, accessibilityTitle] } else { std::ptr::null_mut() };
        if t.is_null() { String::new() } else { (*t).to_string() }
    };
    if all.iter().any(|e| title(*e) == "Extensions") {
        let buttons: Vec<This> = all.into_iter().filter(|e| !matches!(title(*e).as_str(), "" | "Extensions")).collect();
        return if buttons.len() == EXTENSIONS.with_borrow(Vec::len) { buttons[nth] } else { std::ptr::null_mut() };
    }
    all.into_iter().map(|e| extension_button(e, nth, depth + 1)).find(|e| !e.is_null()).unwrap_or(std::ptr::null_mut())
}

unsafe fn open_popup(s: &Step, unseen: This, parent: &AnyObject, popup: Retained<AnyObject>) {
    let over: This = msg_send![parent, window];
    if over.is_null() {
        return;
    }
    // Its page only gets a size once it shows: until then nobody sees it.
    let _: () = msg_send![&*popup, setAlphaValue: 0.0f64];
    let _: () = msg_send![over, addChildWindow: &*popup, ordered: 1isize]; // above it, and moves along with it
    let _: () = msg_send![&*popup, makeKeyAndOrderFront: std::ptr::null::<AnyObject>()];
    POPUP.replace(Some(Popup { extension: s.extension.clone(), window: popup }));
    post_task(ThreadId::UI, Some(&mut Follow::new(Retained::retain(unseen).expect("it's there"), s.x, s.y, 0)));
}

// A popup grows once its page has loaded, and Chromium places it by the button in the unseen window: that window moves.
wrap_task! {
    struct Follow { unseen: Retained<AnyObject>, x: f64, y: f64, tries: u32 }
    impl Task {
        fn execute(&self) {
            let Some(popup) = POPUP.with_borrow(|p| p.as_ref().map(|p| p.window.clone())) else { return };
            unsafe {
                let showing: bool = msg_send![&*popup, isVisible];
                if !showing {
                    POPUP.take();
                    return;
                }
                let at: NSRect = msg_send![&*popup, frame];
                let (dx, dy) = (self.x - at.origin.x - at.size.width, self.y - at.origin.y - at.size.height);
                if dx.abs() > 1.0 || dy.abs() > 1.0 {
                    let from: NSRect = msg_send![&*self.unseen, frame];
                    let _: () = msg_send![&*self.unseen, setFrameOrigin: NSPoint::new(from.origin.x + dx, from.origin.y + dy)];
                    let _: () = msg_send![&*popup, setFrameOrigin: NSPoint::new(at.origin.x + dx, at.origin.y + dy)];
                }
                if at.size.width > 50.0 || self.tries == 60 {
                    let _: () = msg_send![&*popup, setAlphaValue: 1.0f64];
                }
            }
            post_delayed_task(ThreadId::UI, Some(&mut Follow::new(self.unseen.clone(), self.x, self.y, self.tries + 1)), if self.tries < 60 { 16 } else { 150 });
        }
    }
}

// ---------------------------------------------------------------- tabs that extensions open

// A window that Chromium made by itself, for an extension. A tab comes with the client of the page whose unseen window it's
// added to (view.rs), and is a stray as well.
wrap_client! {
    pub struct Stray;
    impl Client {
        fn request_handler(&self) -> Option<RequestHandler> { Some(StrayRequests::new()) }
        fn display_handler(&self) -> Option<DisplayHandler> { Some(StrayAddress::new()) }
        fn life_span_handler(&self) -> Option<LifeSpanHandler> { Some(StrayLife::new()) }
    }
}

wrap_life_span_handler! {
    struct StrayLife;
    impl LifeSpanHandler {
        fn on_after_created(&self, browser: Option<&mut Browser>) {
            if let Some(b) = browser {
                stray(b);
            }
        }

        fn on_before_close(&self, browser: Option<&mut Browser>) {
            if let Some(b) = browser {
                stray_gone(b);
            }
        }
    }
}

wrap_request_handler! {
    struct StrayRequests;
    impl RequestHandler {
        fn on_before_browse(&self, browser: Option<&mut Browser>, frame: Option<&mut Frame>, request: Option<&mut Request>, _user_gesture: i32, _is_redirect: i32) -> i32 {
            let (Some(b), Some(r)) = (browser, request) else { return 0 };
            (frame.is_some_and(|f| f.is_main() != 0) && take_over(b, None, &CefString::from(&r.url()).to_string())) as i32
        }
    }
}

wrap_display_handler! {
    struct StrayAddress;
    impl DisplayHandler {
        fn on_address_change(&self, browser: Option<&mut Browser>, frame: Option<&mut Frame>, url: Option<&CefString>) {
            if let (Some(b), Some(url)) = (browser, url.filter(|_| frame.is_some_and(|f| f.is_main() != 0))) {
                take_over(b, None, &url.to_string());
            }
        }
    }
}

pub fn stray(b: &Browser) {
    STRAYS.with_borrow_mut(|s| s.push((b.clone(), false)));
}

pub fn stray_gone(b: &Browser) {
    let gone: Vec<_> = STRAYS.with_borrow_mut(|s| s.extract_if(.., |(o, _)| o.identifier() == b.identifier()).collect());
    drop(gone);
}

/// Valerie opens a stray's page as a tab of its own, and the stray closes. `beside`: the page whose window it's in.
/// False when it stays: an extension's own little window (a wallet asking for a signature).
pub fn take_over(b: &Browser, beside: Option<u64>, url: &str) -> bool {
    if url.is_empty() || url == "about:blank" || url.starts_with("devtools://") || (url.starts_with("chrome-extension://") && !unsafe { is_ours(window_of(b)) }) {
        return false;
    }
    let Some(id) = beside.or(FRONT.get()) else { return false };
    let first = STRAYS.with_borrow_mut(|s| s.iter_mut().find(|(o, _)| o.identifier() == b.identifier()).is_some_and(|(_, taken)| !std::mem::replace(taken, true)));
    if first {
        view::tell_valerie(id, json!({ "on": "open_tab", "url": url }));
        post_task(ThreadId::UI, Some(&mut CloseStray::new(b.clone(), id, 0)));
    }
    true
}

wrap_task! {
    struct CloseStray { browser: Browser, id: u64, turn: u32 }
    impl Task {
        fn execute(&self) {
            if self.turn == 0 {
                if let Some(h) = self.browser.host() { h.close_browser(1) }
            } else {
                unsafe { put_back(self.id) }
            }
            if self.turn < 10 {
                post_delayed_task(ThreadId::UI, Some(&mut CloseStray::new(self.browser.clone(), self.id, self.turn + 1)), 50);
            }
        }
    }
}
