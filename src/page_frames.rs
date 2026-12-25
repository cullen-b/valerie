//! Frames from other sites in a page: a payment form, an embedded editor, a sign-in box. The page's own scripts can't look
//! into them, but WebKit and Chromium run a script in any frame they're given. Agents see their controls with refs such as f1.ab
//! (mcp.rs, the mcp.snapshot_frames setting); this keeps which frame f1 is, and matches frames to where they show.

use serde_json::Value;

/// A frame as the page that holds it sees it: an <iframe> with its address and its inside size.
#[derive(Debug, Clone, PartialEq)]
pub struct Shown {
    pub src: String,
    pub w: f64,
    pub h: f64,
}

impl Shown {
    pub fn of(v: &Value) -> Shown {
        Shown { src: v["src"].as_str().unwrap_or("").into(), w: v["w"].as_f64().unwrap_or(0.0), h: v["h"].as_f64().unwrap_or(0.0) }
    }
}

/// A frame as its own page sees itself.
#[derive(Debug, Clone, PartialEq)]
pub struct Inside {
    pub n: u64,
    pub url: String,
    pub w: f64,
    pub h: f64,
}

/// Which frame shows in which box: by address and size. A box keeps its first address when its page moves on, and several
/// frames can share an address, so neither says enough alone. None when nothing fits: better no answer than the wrong frame.
pub fn matched(boxes: &[Shown], inside: &[Inside]) -> Vec<Option<u64>> {
    let origin = |u: &str| url::Url::parse(u).ok().map(|u| u.origin().ascii_serialization()).filter(|o| o != "null");
    let mut fits = Vec::new();
    for (b, at) in boxes.iter().enumerate() {
        for (i, f) in inside.iter().enumerate() {
            let size = (at.w - f.w).abs() <= 1.0 && (at.h - f.h).abs() <= 1.0;
            let same = !at.src.is_empty() && at.src == f.url;
            let site = origin(&at.src).is_some() && origin(&at.src) == origin(&f.url);
            if same || size {
                fits.push((4 * same as u8 + 3 * size as u8 + site as u8, b, i));
            }
        }
    }
    // Best fits first; among equals, the page's order is the frames' order.
    fits.sort_by_key(|(score, b, i)| (std::cmp::Reverse(*score), *b, *i));
    let (mut found, mut taken) = (vec![None; boxes.len()], vec![false; inside.len()]);
    for (_, b, i) in fits {
        if found[b].is_none() && !taken[i] {
            found[b] = Some(inside[i].n);
            taken[i] = true;
        }
    }
    found
}

/// "f2.ab" is ref ab in frame 2.
pub fn split_ref(r: &str) -> Option<(u64, &str)> {
    let (frame, rest) = r.split_once('.')?;
    Some((frame.strip_prefix('f')?.parse().ok()?, rest)).filter(|(_, rest)| !rest.is_empty())
}

#[cfg(target_os = "macos")]
mod mac {
    use objc2::rc::Retained;
    use objc2::runtime::AnyObject;
    use objc2::{class, msg_send, sel};
    use objc2_foundation::NSString;
    use std::cell::RefCell;
    use std::collections::HashMap;
    use wry::WebViewExtMacOS;

    /// What an engine wants to be given to run a script in a frame.
    #[derive(Clone)]
    enum Handle {
        WebKit(Retained<AnyObject>),
        /// The page's number in chromium_view.rs, and Chromium's name for the frame.
        Chromium(u64, String),
    }

    /// A frame's number in its engine, and its handle (None once it's gone).
    type Known = (u64, Option<Handle>);

    /// Chromium names its frames; the rest of Valerie knows them by number.
    fn number(name: &str) -> u64 {
        use std::hash::{DefaultHasher, Hash, Hasher};
        let mut h = DefaultHasher::new();
        name.hash(&mut h);
        h.finish()
    }

    /// Keeps a tab's frames under the numbers they had, new ones after them.
    fn known(tab: u64, now: Vec<(u64, Handle, String)>) -> Vec<(u64, String)> {
        KNOWN.with_borrow_mut(|k| {
            let known = k.entry(tab).or_default();
            if !known.iter().any(|(id, _)| now.iter().any(|(n, ..)| n == id)) {
                known.clear();
            }
            known.iter_mut().for_each(|(_, handle)| *handle = None);
            now.into_iter()
                .map(|(id, handle, url)| {
                    let at = known.iter().position(|(k, _)| *k == id).unwrap_or(known.len());
                    if at == known.len() {
                        known.push((id, None));
                    }
                    known[at].1 = Some(handle);
                    (at as u64 + 1, url)
                })
                .collect()
        })
    }

    thread_local! {
        /// Each tab's frames, f1 first. A frame keeps its number for as long as the tab shows any of the same frames.
        static KNOWN: RefCell<HashMap<u64, Vec<Known>>> = RefCell::new(HashMap::new());
    }

    unsafe fn address(info: *mut AnyObject) -> String {
        let request: *mut AnyObject = msg_send![info, request];
        let url: *mut AnyObject = if request.is_null() { request } else { msg_send![request, URL] };
        let text: Option<Retained<NSString>> = if url.is_null() { None } else { msg_send![url, absoluteString] };
        text.map(|t| t.to_string()).unwrap_or_default()
    }

    unsafe fn inside(node: *mut AnyObject, out: &mut Vec<(u64, Retained<AnyObject>)>) {
        let children: *mut AnyObject = msg_send![node, childFrames];
        let count: usize = if children.is_null() { 0 } else { msg_send![children, count] };
        for i in 0..count.min(60) {
            let child: *mut AnyObject = msg_send![children, objectAtIndex: i];
            let info: *mut AnyObject = msg_send![child, info];
            let handle: *mut AnyObject = if info.is_null() { info } else { msg_send![info, _handle] };
            if !handle.is_null() {
                let id: u64 = msg_send![handle, frameID];
                out.extend(Retained::retain(info).map(|info| (id, info)));
            }
            if out.len() < 60 {
                inside(child, out);
            }
        }
    }

    /// The frames in this tab's page, their number first and then their address.
    pub fn list(wv: &wry::WebView, tab: u64, done: impl FnOnce(Vec<(u64, String)>) + 'static) {
        let v = wv.webview();
        let can: bool = unsafe { msg_send![&*v, respondsToSelector: sel!(_frames:)] };
        // Chromium shows its page over an empty WebKit one, which has no frames to tell.
        if let Some(page) = crate::chromium_view::number(Retained::as_ptr(&v) as *mut AnyObject) {
            return crate::chromium_view::frames(page, move |all| {
                done(known(tab, all.into_iter().map(|(name, url)| (number(&name), Handle::Chromium(page, name), url)).collect()));
            });
        }
        if !can {
            return done(vec![]);
        }
        let done = RefCell::new(Some(done));
        let told = block2::RcBlock::new(move |root: *mut AnyObject| {
            let Some(done) = done.borrow_mut().take() else { return };
            let mut now = Vec::new();
            if !root.is_null() {
                unsafe { inside(root, &mut now) };
            }
            let now = now.into_iter().map(|(id, info)| {
                let url = unsafe { address(Retained::as_ptr(&info) as *mut AnyObject) };
                (id, Handle::WebKit(info), url)
            });
            done(known(tab, now.collect()));
        });
        let _: () = unsafe { msg_send![&*v, _frames: &*told] };
    }

    /// Runs a script in frame `n` of this tab; its text comes back.
    pub fn eval(wv: &wry::WebView, tab: u64, n: u64, js: &str, done: impl FnOnce(Result<String, String>) + 'static) {
        const GONE: &str = "that frame isn't on the page any more: take a new snapshot";
        let info = KNOWN.with_borrow(|k| k.get(&tab).and_then(|f| f.get((n as usize).checked_sub(1)?)).and_then(|(_, info)| info.clone()));
        let info = match info {
            Some(Handle::WebKit(info)) => info,
            Some(Handle::Chromium(page, name)) => return crate::chromium_view::run_in_frame(page, &name, js, move |r| done(r.ok_or_else(|| GONE.into()))),
            None => return done(Err(GONE.into())),
        };
        let done = RefCell::new(Some(done));
        let answered = block2::RcBlock::new(move |result: *mut AnyObject, error: *mut AnyObject| {
            let Some(done) = done.borrow_mut().take() else { return };
            let text: bool = !result.is_null() && unsafe { msg_send![result, isKindOfClass: class!(NSString)] };
            done(match unsafe { (text, Retained::retain(result as *mut NSString)) } {
                (true, Some(s)) => Ok(s.to_string()),
                _ if error.is_null() => Err("the script didn't run in that frame".into()),
                _ => Err(GONE.into()),
            });
        });
        let v = wv.webview();
        unsafe {
            let world: *mut AnyObject = msg_send![class!(WKContentWorld), pageWorld];
            let _: () = msg_send![&*v, evaluateJavaScript: &*NSString::from_str(js), inFrame: &*info, inContentWorld: world, completionHandler: &*answered];
        }
    }

    pub fn forget(tab: u64) {
        KNOWN.with_borrow_mut(|k| k.remove(&tab));
    }

    /// Frames with a sign-in box, newest last: their number and what reaches them again (logins_ui.rs).
    const LOGIN_FRAMES: usize = 40;
    thread_local! {
        static LOGINS: RefCell<Vec<(u64, Handle)>> = const { RefCell::new(Vec::new()) };
    }

    fn keep_handle(id: u64, handle: Handle) -> u64 {
        LOGINS.with_borrow_mut(|l| {
            l.retain(|(n, _)| *n != id);
            if l.len() >= LOGIN_FRAMES {
                l.remove(0);
            }
            l.push((id, handle));
        });
        id
    }

    fn login_frame(id: u64) -> Option<Handle> {
        LOGINS.with_borrow(|l| l.iter().find(|(n, _)| *n == id).map(|(_, h)| h.clone()))
    }

    /// The number of a frame in Chromium that said something.
    pub fn chromium_sender(page: u64, name: &str) -> u64 {
        keep_handle(number(name), Handle::Chromium(page, name.to_string()))
    }

    pub fn in_chromium(id: u64) -> bool {
        matches!(login_frame(id), Some(Handle::Chromium(..)))
    }

    /// `run` for a frame in Chromium.
    pub fn run_in_chromium(id: u64, js: &str, done: impl FnOnce(String) + 'static) {
        if let Some(Handle::Chromium(page, name)) = login_frame(id) {
            crate::chromium_view::run_in_frame(page, &name, js, move |r| done(r.unwrap_or_default()));
        }
    }

    unsafe fn keep(info: *mut AnyObject) -> Option<u64> {
        let handle: *mut AnyObject = if info.is_null() || !msg_send![info, respondsToSelector: sel!(_handle)] { return None } else { msg_send![info, _handle] };
        let info = Retained::retain(info).filter(|_| !handle.is_null())?;
        Some(keep_handle(msg_send![handle, frameID], Handle::WebKit(info)))
    }

    /// The frame a message came from (wry's "valerie-frame", good only while its handler runs): its number, and its origin in
    /// WebKit's own words. None for a frame without one, such as a sandboxed frame.
    pub fn sender(info: usize) -> Option<(u64, String)> {
        let info = info as *mut AnyObject;
        unsafe {
            let origin: *mut AnyObject = if info.is_null() { info } else { msg_send![info, securityOrigin] };
            if origin.is_null() {
                return None;
            }
            let protocol: Option<Retained<NSString>> = msg_send![origin, protocol];
            let host: Option<Retained<NSString>> = msg_send![origin, host];
            let port: isize = msg_send![origin, port];
            let host = host.map(|h| h.to_string()).filter(|h| !h.is_empty())?;
            let port = if port > 0 { format!(":{port}") } else { String::new() };
            let origin = crate::passwords::origin_of(&format!("{}://{host}{port}", protocol?))?;
            Some((keep(info)?, origin))
        }
    }

    unsafe fn run_in(view: *mut AnyObject, info: *mut AnyObject, js: &str, done: impl FnOnce(String) + 'static) {
        let done = RefCell::new(Some(done));
        let answered = block2::RcBlock::new(move |result: *mut AnyObject, _error: *mut AnyObject| {
            let Some(done) = done.borrow_mut().take() else { return };
            let text: bool = !result.is_null() && msg_send![result, isKindOfClass: class!(NSString)];
            done(if text { (*(result as *mut NSString)).to_string() } else { String::new() });
        });
        let world: *mut AnyObject = msg_send![class!(WKContentWorld), pageWorld];
        let _: () = msg_send![view, evaluateJavaScript: &*NSString::from_str(js), inFrame: info, inContentWorld: world, completionHandler: &*answered];
    }

    /// Runs a script in a frame that `sender` or `ask_all` told of. The frame may hold another page by now: the script checks.
    pub fn run(view: &impl crate::platform::PageView, id: u64, js: &str, done: impl FnOnce(String) + 'static) {
        match login_frame(id) {
            Some(Handle::WebKit(info)) => unsafe { run_in(view.raw(), Retained::as_ptr(&info) as *mut AnyObject, js, done) },
            _ => done(String::new()),
        }
    }

    /// Runs a script in the page (None) and in every frame of it; what each said comes back, the page's own first.
    pub fn ask_all(view: &impl crate::platform::PageView, js: &'static str, done: impl FnOnce(Vec<(Option<u64>, String)>) + 'static) {
        if let Some(page) = crate::chromium_view::number(view.raw()) {
            return crate::chromium_view::frames(page, move |all| {
                let places: Vec<_> = std::iter::once(None).chain(all.into_iter().map(|(name, _)| Some(name))).collect();
                crate::chromium_view::ask_in(page, &places.clone(), js, move |said| {
                    done(places.into_iter().zip(said).map(|(place, said)| {
                        let said = said.unwrap_or_default();
                        (place.filter(|_| !said.is_empty()).map(|name| chromium_sender(page, &name)), said)
                    }).collect());
                });
            });
        }
        let Some(view) = (unsafe { Retained::retain(view.raw()) }) else { return done(vec![]) };
        let as_ptr = |v: &Retained<AnyObject>| Retained::as_ptr(v) as *mut AnyObject;
        let can: bool = unsafe { msg_send![&*view, respondsToSelector: sel!(_frames:)] };
        if !can {
            return unsafe { run_in(as_ptr(&view), std::ptr::null_mut(), js, move |s| done(vec![(None, s)])) };
        }
        let (done, asked) = (RefCell::new(Some(done)), view.clone());
        let told = block2::RcBlock::new(move |root: *mut AnyObject| {
            let Some(done) = done.borrow_mut().take() else { return };
            let mut frames = Vec::new();
            if !root.is_null() {
                unsafe { inside(root, &mut frames) };
            }
            let all: Vec<_> = std::iter::once(None).chain(frames.into_iter().map(Some)).collect();
            let answers = std::rc::Rc::new(RefCell::new((all.len(), vec![(None, String::new()); all.len()], Some(done))));
            for (i, frame) in all.into_iter().enumerate() {
                let answers = answers.clone();
                let info = frame.as_ref().map_or(std::ptr::null_mut(), |(_, info)| as_ptr(info));
                let heard = move |said: String| {
                    let mut a = answers.borrow_mut();
                    let id = frame.as_ref().filter(|_| !said.is_empty()).and_then(|(_, info)| unsafe { keep(as_ptr(info)) });
                    a.1[i] = (id, said);
                    a.0 -= 1;
                    if a.0 > 0 {
                        return;
                    }
                    if let Some(done) = a.2.take() {
                        let all = std::mem::take(&mut a.1);
                        drop(a);
                        done(all);
                    }
                };
                unsafe { run_in(as_ptr(&asked), info, js, heard) };
            }
        });
        let _: () = unsafe { msg_send![&*view, _frames: &*told] };
    }
}

#[cfg(target_os = "macos")]
pub use mac::{ask_all, chromium_sender, eval, forget, in_chromium, list, run, run_in_chromium, sender};

#[cfg(not(target_os = "macos"))]
mod other {
    pub fn list(_: &wry::WebView, _: u64, done: impl FnOnce(Vec<(u64, String)>) + 'static) {
        done(vec![]);
    }
    pub fn eval(_: &wry::WebView, _: u64, _: u64, _: &str, done: impl FnOnce(Result<String, String>) + 'static) {
        done(Err("frames from other sites can't be reached on this system yet".into()));
    }
    pub fn forget(_: u64) {}
}
#[cfg(not(target_os = "macos"))]
pub use other::{eval, forget, list};

#[cfg(test)]
mod tests {
    use super::{matched, split_ref, Inside, Shown};

    fn shown(src: &str, w: f64, h: f64) -> Shown {
        Shown { src: src.into(), w, h }
    }
    fn frame(n: u64, url: &str, w: f64, h: f64) -> Inside {
        Inside { n, url: url.into(), w, h }
    }

    #[test]
    fn frames_are_matched_to_where_they_show() {
        // Three card fields at one address (as Stripe makes them) are told apart by size, whatever order they loaded in.
        let boxes = [shown("https://js.stripe.com/f", 300.0, 20.0), shown("https://js.stripe.com/f", 140.0, 20.0)];
        let inside = [frame(1, "https://js.stripe.com/f", 140.0, 20.0), frame(2, "https://js.stripe.com/f", 300.0, 20.0)];
        assert_eq!(matched(&boxes, &inside), [Some(2), Some(1)]);
        // One that moved on to another address still fits by size; the exact address wins over a size alone.
        let inside = [frame(1, "https://a.com/two", 300.0, 200.0), frame(2, "https://b.com/", 300.0, 200.0)];
        assert_eq!(matched(&[shown("https://a.com/one", 300.0, 200.0), shown("https://b.com/", 300.0, 200.0)], &inside), [Some(1), Some(2)]);
        // Equal in everything: in order. Fitting nothing: none.
        let same = [shown("https://a.com/", 10.0, 10.0), shown("https://a.com/", 10.0, 10.0)];
        assert_eq!(matched(&same, &[frame(4, "https://a.com/", 10.0, 10.0), frame(5, "https://a.com/", 10.0, 10.0)]), [Some(4), Some(5)]);
        assert_eq!(matched(&[shown("https://a.com/", 10.0, 10.0)], &[frame(1, "https://b.com/", 99.0, 10.0)]), [None]);
    }

    #[test]
    fn a_ref_says_its_frame() {
        assert_eq!(split_ref("f2.ab"), Some((2, "ab")));
        for plain in ["ab", "fa", "f.ab", "f2.", "12", "x2.ab"] {
            assert_eq!(split_ref(plain), None, "{plain}");
        }
    }
}
