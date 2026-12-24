//! Trackpad gestures on a page in Chromium. Chrome's own "two fingers sideways goes back" knows nothing of Valerie's settings
//! or of the pages it kept from before a restart, so this takes its place. An arrow follows your fingers, and lifting them goes.
//! The page says first whether it has something to scroll that way itself (content.js, "swipe_sides").
use super::{of, This};
use block2::RcBlock;
use objc2::rc::Retained;
use objc2::runtime::{AnyObject, Bool};
use objc2::{class, msg_send, sel};
use objc2_foundation::{NSPoint, NSRect, NSSize, NSString};
use std::cell::RefCell;
use std::ffi::c_void;
use std::time::{Duration, Instant};

/// How far the fingers scroll before lifting them goes there.
const FAR: f64 = 120.0;
/// Scrolls closer together than this are one to the page: it says nothing new about the second.
const GAP: Duration = Duration::from_millis(150);
const SIZE: f64 = 40.0;

/// What a page said about the scroll under the mouse: whether it takes one to the left and one to the right.
struct Sides {
    view: This,
    left: bool,
    right: bool,
    at: Instant,
    accent: (f64, f64, f64),
}

/// One touch of the trackpad, from the fingers' start until they lift.
struct Touch {
    view: This,
    began: Instant,
    /// The page was scrolling until just before, so what it said then still holds.
    going_on: bool,
    x: f64,
    y: f64,
    way: Way,
    arrow: Option<Arrow>,
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum Way {
    Unsure,
    Back,
    Forward,
    /// An ordinary scroll, or one that the page takes.
    No,
}

struct Arrow {
    disc: Retained<AnyObject>,
    /// Its color once lifting your fingers goes there.
    accent: (f64, f64, f64),
    ready: bool,
}

thread_local! {
    static SIDES: RefCell<Option<Sides>> = const { RefCell::new(None) };
    static TOUCH: RefCell<Option<Touch>> = const { RefCell::new(None) };
    static LAST: RefCell<Option<(This, Instant)>> = const { RefCell::new(None) };
}

extern "C" {
    fn CGPathCreateMutable() -> *mut c_void;
    fn CGPathMoveToPoint(path: *mut c_void, m: *const c_void, x: f64, y: f64);
    fn CGPathAddLineToPoint(path: *mut c_void, m: *const c_void, x: f64, y: f64);
    fn CGPathRelease(path: *mut c_void);
}

/// Which way a touch goes once it's clear: sideways first, not a scroll up or down that drifts.
fn way(x: f64, y: f64) -> Way {
    match (x.abs(), y.abs()) {
        (x, y) if x + y < 8.0 => Way::Unsure,
        (across, down) if across < down * 2.0 => Way::No,
        _ if x > 0.0 => Way::Back,
        _ => Way::Forward,
    }
}

/// The page's answer (content.js).
pub fn page_says(wv: &wry::WebView, left: bool, right: bool, accent: (f64, f64, f64)) {
    use wry::WebViewExtMacOS;
    let view = Retained::as_ptr(&wv.webview()) as This;
    SIDES.set(Some(Sides { view, left, right, at: Instant::now(), accent }));
}

/// Listens to the trackpad from now on. Once, when Chromium starts.
pub fn watch() {
    let handler = RcBlock::new(|event: *mut AnyObject| -> *mut AnyObject {
        let kind: usize = unsafe { msg_send![event, type] };
        let keep = match kind {
            22 => scroll(event),
            30 | 32 => pinch(event),
            31 => three_fingers(event),
            _ => true,
        };
        if keep { event } else { std::ptr::null_mut() }
    });
    stop_chromes_own();
    // Scroll wheel, magnify, swipe, and the double tap with two fingers that zooms to what's under them.
    unsafe {
        let _: *mut AnyObject = msg_send![class!(NSEvent), addLocalMonitorForEventsMatchingMask: (1u64 << 22) | (1 << 30) | (1 << 31) | (1 << 32), handler: &*handler];
    }
}

/// Both would answer the same swipe and go back twice.
fn stop_chromes_own() {
    extern "C-unwind" fn not_mine(_: *mut AnyObject, _: objc2::runtime::Sel, _: *mut AnyObject) -> Bool {
        Bool::NO
    }
    let method = objc2::runtime::AnyClass::get(c"HistorySwiper").and_then(|c| c.instance_method(sel!(handleEvent:)));
    match method {
        Some(m) => unsafe {
            m.set_implementation(std::mem::transmute::<extern "C-unwind" fn(*mut AnyObject, objc2::runtime::Sel, *mut AnyObject) -> Bool, objc2::runtime::Imp>(not_mine));
        },
        None => crate::log::line("chromium", "couldn't find Chrome's own swipe to turn it off: one swipe may go back twice"),
    }
}

/// The Chromium page under the mouse, when nothing of Valerie's lies on top of it.
fn page_under(event: *mut AnyObject) -> Option<This> {
    unsafe {
        let window: *mut AnyObject = msg_send![event, window];
        if window.is_null() {
            return None;
        }
        let content: *mut AnyObject = msg_send![window, contentView];
        let frame: *mut AnyObject = msg_send![content, superview];
        let at: NSPoint = msg_send![event, locationInWindow];
        let mut v: *mut AnyObject = msg_send![frame, hitTest: at];
        while !v.is_null() {
            if of(v).is_some() {
                return Some(v);
            }
            v = msg_send![v, superview];
        }
        None
    }
}

fn allowed(view: This) -> bool {
    unsafe {
        let here: Bool = msg_send![view, allowsBackForwardNavigationGestures];
        here.as_bool()
    }
}

fn scroll(event: *mut AnyObject) -> bool {
    let (phase, x, y): (usize, f64, f64) = unsafe { (msg_send![event, phase], msg_send![event, scrollingDeltaX], msg_send![event, scrollingDeltaY]) };
    match phase {
        // Began.
        1 => {
            let_go(false);
            // "Swipe between pages" in the Mac's own settings.
            let on: Bool = unsafe { msg_send![class!(NSEvent), isSwipeTrackingFromScrollEventsEnabled] };
            let Some(view) = page_under(event).filter(|v| on.as_bool() && allowed(*v)) else {
                LAST.set(None);
                return true;
            };
            let going_on = LAST.with_borrow(|l| l.is_some_and(|(v, at)| v == view && at.elapsed() < GAP));
            TOUCH.set(Some(Touch { view, began: Instant::now(), going_on, x, y, way: way(x, y), arrow: None }));
        }
        // Changed.
        4 => TOUCH.with_borrow_mut(|t| {
            if let Some(t) = t {
                t.x += x;
                t.y += y;
                follow(t);
            }
        }),
        // Ended; cancelled.
        8 => let_go(true),
        16 => let_go(false),
        _ => {}
    }
    // The glide after a touch counts too: the page hears it as the same scroll.
    if let Some(view) = TOUCH.with_borrow(|t| t.as_ref().map(|t| t.view)).or_else(|| page_under(event)) {
        LAST.set(Some((view, Instant::now())));
    }
    true
}

fn follow(t: &mut Touch) {
    if t.way == Way::Unsure {
        t.way = way(t.x, t.y);
    }
    if !matches!(t.way, Way::Back | Way::Forward) {
        return;
    }
    let back = t.way == Way::Back;
    if t.arrow.is_none() {
        // Until the page has said something about this touch there's nothing to show.
        let Some((taken, accent)) = SIDES.with_borrow(|s| {
            let s = s.as_ref().filter(|s| s.view == t.view && (t.going_on || s.at >= t.began))?;
            Some((if back { s.left } else { s.right }, s.accent))
        }) else {
            return;
        };
        let there = of(t.view).is_some_and(|p| super::can_step(&p, !back));
        if taken || !there {
            t.way = Way::No;
            return;
        }
        t.arrow = arrow(t.view, back, accent);
    }
    let far = (if back { t.x } else { -t.x }).max(0.0) / FAR;
    if let Some(a) = &mut t.arrow {
        a.ready = far >= 1.0;
        place(t.view, a, back, far.min(1.0));
    }
}

fn let_go(lifted: bool) {
    let Some(t) = TOUCH.take() else { return };
    let Some(a) = t.arrow else { return };
    if lifted && a.ready {
        unsafe {
            let _: *mut AnyObject = if t.way == Way::Back { msg_send![t.view, goBack] } else { msg_send![t.view, goForward] };
        }
    }
    unsafe {
        let _: () = msg_send![&*a.disc, setOpacity: 0.0f32];
        let _: () = msg_send![&*a.disc, performSelector: sel!(removeFromSuperlayer), withObject: std::ptr::null_mut::<AnyObject>(), afterDelay: 0.3f64];
    }
}

/// A round button with an arrow, half out of the page's edge. A layer, so it's never in the way of a click.
fn arrow(view: This, back: bool, accent: (f64, f64, f64)) -> Option<Arrow> {
    unsafe {
        let page: *mut AnyObject = msg_send![view, layer];
        if page.is_null() {
            return None;
        }
        let bounds = NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(SIZE, SIZE));
        let disc: Retained<AnyObject> = msg_send![class!(CALayer), new];
        let line: Retained<AnyObject> = msg_send![class!(CAShapeLayer), new];
        let _: () = msg_send![&*disc, setBounds: bounds];
        let _: () = msg_send![&*disc, setCornerRadius: SIZE / 2.0];
        let _: () = msg_send![&*disc, setZPosition: 1e6f64];
        let _: () = msg_send![&*disc, setName: &*NSString::from_str("valerie-swipe")];
        let point = if back { -1.0 } else { 1.0 };
        let mid = SIZE / 2.0;
        let path = CGPathCreateMutable();
        let none = std::ptr::null();
        CGPathMoveToPoint(path, none, mid - point * 7.0, mid);
        CGPathAddLineToPoint(path, none, mid + point * 7.0, mid);
        CGPathMoveToPoint(path, none, mid + point, mid - 6.0);
        CGPathAddLineToPoint(path, none, mid + point * 7.0, mid);
        CGPathAddLineToPoint(path, none, mid + point, mid + 6.0);
        let white: *mut AnyObject = msg_send![class!(NSColor), whiteColor];
        let _: () = msg_send![&*line, setFrame: bounds];
        // By name: these take Core Graphics' own types.
        let key = |k: &str| NSString::from_str(k);
        let _: () = msg_send![&*line, setValue: path as *mut AnyObject, forKey: &*key("path")];
        let _: () = msg_send![&*line, setValue: std::ptr::null_mut::<AnyObject>(), forKey: &*key("fillColor")];
        let cg: *mut c_void = cg_color(white);
        let _: () = msg_send![&*line, setValue: cg as *mut AnyObject, forKey: &*key("strokeColor")];
        let _: () = msg_send![&*line, setLineWidth: 2.2f64];
        let _: () = msg_send![&*line, setLineCap: &*key("round")];
        let _: () = msg_send![&*line, setLineJoin: &*key("round")];
        CGPathRelease(path);
        let _: () = msg_send![&*disc, addSublayer: &*line];
        let _: () = msg_send![page, addSublayer: &*disc];
        Some(Arrow { disc, accent, ready: false })
    }
}

/// `CGColor` of an NSColor. Asked for past objc2, which checks a return type that isn't an object's.
unsafe fn cg_color(color: *mut AnyObject) -> *mut c_void {
    extern "C" {
        fn objc_msgSend();
    }
    let ask: unsafe extern "C" fn(*mut AnyObject, objc2::runtime::Sel) -> *mut c_void = std::mem::transmute(objc_msgSend as *const ());
    ask(color, sel!(CGColor))
}

fn place(view: This, a: &Arrow, back: bool, far: f64) {
    unsafe {
        let page: NSRect = msg_send![view, bounds];
        // Slower towards the end, so it settles where it says "let go".
        let eased = 1.0 - (1.0 - far) * (1.0 - far);
        let inside = eased * (SIZE + 12.0) - SIZE / 2.0;
        let x = if back { inside } else { page.size.width - inside };
        let (r, g, b, alpha) = if a.ready { (a.accent.0, a.accent.1, a.accent.2, 1.0) } else { (0.11, 0.11, 0.125, 0.82) };
        let color: *mut AnyObject = msg_send![class!(NSColor), colorWithSRGBRed: r, green: g, blue: b, alpha: alpha];
        // At once: it's your fingers that move it.
        let _: () = msg_send![class!(CATransaction), begin];
        let _: () = msg_send![class!(CATransaction), setDisableActions: true];
        let _: () = msg_send![&*a.disc, setPosition: NSPoint::new(x, page.size.height / 2.0)];
        let _: () = msg_send![&*a.disc, setOpacity: (0.35 + 0.65 * eased) as f32];
        let _: () = msg_send![&*a.disc, setValue: cg_color(color) as *mut AnyObject, forKey: &*NSString::from_str("backgroundColor")];
        let _: () = msg_send![class!(CATransaction), commit];
    }
}

/// Chromium's own pinching doesn't know `gestures.pinch_to_zoom`. False: it doesn't hear of this one.
fn pinch(event: *mut AnyObject) -> bool {
    let Some(view) = page_under(event) else { return true };
    let on: Bool = unsafe { msg_send![view, allowsMagnification] };
    if let Some(p) = of(view).filter(|_| on.as_bool()) {
        p.pinched.set(true);
    }
    on.as_bool()
}

/// "Swipe with three fingers" in the Mac's own settings: one event a swipe.
fn three_fingers(event: *mut AnyObject) -> bool {
    let x: f64 = unsafe { msg_send![event, deltaX] };
    let Some(view) = page_under(event).filter(|v| x != 0.0 && allowed(*v)) else { return true };
    unsafe {
        let _: *mut AnyObject = if x > 0.0 { msg_send![view, goBack] } else { msg_send![view, goForward] };
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_touch_is_sideways_only_when_it_clearly_is() {
        assert_eq!(way(3.0, 2.0), Way::Unsure);
        assert_eq!(way(20.0, 4.0), Way::Back);
        assert_eq!(way(-20.0, 4.0), Way::Forward);
        assert_eq!(way(20.0, 15.0), Way::No, "a slanted scroll");
        assert_eq!(way(1.0, 30.0), Way::No);
    }
}
