//! Sites that ask for a certificate of yours (company sign-in, smart cards): WebKit leaves the choice to the browser, and
//! without one such a site only ever says no. The certificates are the Keychain's own; Valerie never reads their keys.
use objc2::runtime::AnyObject;
use objc2::{class, msg_send, rc::Retained};
use objc2_foundation::{NSPoint, NSRect, NSSize, NSString};
use std::{
    cell::RefCell,
    collections::HashMap,
    ffi::c_void,
    time::{Duration, Instant},
};

type Done = block2::RcBlock<dyn Fn(isize, *mut AnyObject)>;

/// What was chosen for a site, until Valerie quits. "None" holds for a short while only, so that one page's many requests
/// ask once and a reload asks again.
#[derive(Clone)]
enum Chosen {
    Identity(Retained<AnyObject>),
    None(Instant),
}

thread_local! {
    static CHOSEN: RefCell<HashMap<String, Chosen>> = RefCell::new(HashMap::new());
    /// Requests that wait for the same question.
    static WAITING: RefCell<HashMap<String, Vec<Done>>> = RefCell::new(HashMap::new());
}

#[link(name = "Security", kind = "framework")]
extern "C" {
    static kSecClass: *const AnyObject;
    static kSecClassIdentity: *const AnyObject;
    static kSecReturnRef: *const AnyObject;
    static kSecMatchLimit: *const AnyObject;
    static kSecMatchLimitAll: *const AnyObject;
    static kSecMatchIssuers: *const AnyObject;
    static kSecMatchPolicy: *const AnyObject;
    static kSecMatchSearchList: *const AnyObject;
    fn SecItemCopyMatching(query: *const AnyObject, result: *mut *mut AnyObject) -> i32;
    fn SecPolicyCreateSSL(server: u8, hostname: *const AnyObject) -> *mut AnyObject;
    fn SecIdentityCopyCertificate(identity: *const AnyObject, out: *mut *mut AnyObject) -> i32;
    fn SecCertificateCopySubjectSummary(cert: *const AnyObject) -> *mut NSString;
    fn SecCertificateCopyNormalizedIssuerSequence(cert: *const AnyObject) -> *mut AnyObject;
    fn SecKeychainOpen(path: *const std::ffi::c_char, out: *mut *mut AnyObject) -> i32;
}

/// The certificates with a key that this Mac holds and that the site's list of issuers allows (an empty list allows all).
unsafe fn identities(issuers: *mut AnyObject) -> Vec<Retained<AnyObject>> {
    let q: *mut AnyObject = msg_send![class!(NSMutableDictionary), dictionary];
    let yes: *mut AnyObject = msg_send![class!(NSNumber), numberWithBool: true];
    let mut put = |k: *const AnyObject, v: *const AnyObject| {
        let _: () = msg_send![q, setObject: v, forKey: k];
    };
    put(kSecClass, kSecClassIdentity);
    put(kSecReturnRef, yes);
    put(kSecMatchLimit, kSecMatchLimitAll);
    if let Some(policy) = Retained::from_raw(SecPolicyCreateSSL(0, std::ptr::null())) {
        put(kSecMatchPolicy, Retained::as_ptr(&policy));
    }
    let n: usize = if issuers.is_null() { 0 } else { msg_send![issuers, count] };
    if n > 0 {
        put(kSecMatchIssuers, issuers);
    }
    // A test brings its own keychain, so it never touches the one of whoever uses this Mac.
    if crate::platform::test_windows().is_some() {
        let Some(path) = std::env::var("VALERIE_TEST_KEYCHAIN").ok().and_then(|p| std::ffi::CString::new(p).ok()) else { return Vec::new() };
        let mut keychain = std::ptr::null_mut();
        SecKeychainOpen(path.as_ptr(), &mut keychain);
        let Some(keychain) = Retained::from_raw(keychain) else { return Vec::new() };
        let list: *mut AnyObject = msg_send![class!(NSArray), arrayWithObject: &*keychain];
        put(kSecMatchSearchList, list);
    }
    let mut out = std::ptr::null_mut();
    if SecItemCopyMatching(q, &mut out) != 0 {
        return Vec::new();
    }
    let Some(found) = Retained::from_raw(out) else { return Vec::new() };
    let n: usize = msg_send![&*found, count];
    (0..n)
        .filter_map(|i| {
            let one: *mut AnyObject = msg_send![&*found, objectAtIndex: i];
            Retained::retain(one)
        })
        .collect()
}

/// "Name (issued by Issuer)", and the same name twice gets a number.
fn told_apart(names: Vec<String>) -> Vec<String> {
    let mut seen: HashMap<String, usize> = HashMap::new();
    names
        .into_iter()
        .map(|n| {
            let k = seen.entry(n.clone()).or_default();
            *k += 1;
            if *k == 1 { n } else { format!("{n} – {k}") }
        })
        .collect()
}

unsafe fn name(identity: &AnyObject) -> String {
    let mut cert = std::ptr::null_mut();
    SecIdentityCopyCertificate(identity, &mut cert);
    let Some(cert) = Retained::from_raw(cert) else { return "Certificate".into() };
    let subject = Retained::from_raw(SecCertificateCopySubjectSummary(&*cert)).map(|s| s.to_string()).unwrap_or_else(|| "Certificate".into());
    let issuer = Retained::from_raw(SecCertificateCopyNormalizedIssuerSequence(&*cert)).and_then(|d| {
        let (len, bytes): (usize, *const u8) = (msg_send![&*d, length], msg_send![&*d, bytes]);
        (len > 0).then(|| common_name(std::slice::from_raw_parts(bytes, len))).flatten()
    });
    match issuer {
        Some(i) => format!("{subject} (issued by {i})"),
        None => subject,
    }
}

/// The common name (2.5.4.3) in a DER-encoded name.
fn common_name(der: &[u8]) -> Option<String> {
    const CN: [u8; 5] = [6, 3, 0x55, 4, 3];
    let at = der.windows(5).rposition(|w| w == CN)? + 5;
    let len = *der.get(at + 1).filter(|l| **l < 0x80)? as usize;
    let text = String::from_utf8_lossy(der.get(at + 2..at + 2 + len)?).trim().to_string();
    (!text.is_empty()).then_some(text)
}

unsafe fn finish(site: &str, identity: Option<Retained<AnyObject>>) {
    let choice = match &identity {
        Some(i) => Chosen::Identity(i.clone()),
        None => Chosen::None(Instant::now()),
    };
    CHOSEN.with_borrow_mut(|c| c.insert(site.to_string(), choice.clone()));
    for done in WAITING.with_borrow_mut(|w| w.remove(site)).unwrap_or_default() {
        reply(&done, &choice);
    }
}

unsafe fn reply(done: &Done, choice: &Chosen) {
    match choice {
        // 1 = kept until Valerie quits.
        Chosen::Identity(i) => {
            let cred: *mut AnyObject = msg_send![class!(NSURLCredential), credentialWithIdentity: Retained::as_ptr(i) as *mut c_void, certificates: std::ptr::null_mut::<AnyObject>(), persistence: 1usize];
            done.call((0, cred));
        }
        // Use "nothing": the site is told that there's no certificate.
        Chosen::None(_) => done.call((0, std::ptr::null_mut())),
    }
}

/// A page in WebKit asked (`space` is its NSURLProtectionSpace).
/// # Safety
/// On the main thread, with a live view and protection space.
pub unsafe fn asked(view: *mut AnyObject, space: *mut AnyObject, done: Done) {
    let host: *mut NSString = msg_send![space, host];
    let host = if host.is_null() { String::new() } else { (*host).to_string() };
    let port: isize = msg_send![space, port];
    let site = format!("{host}:{port}");
    if let Some(c) = CHOSEN.with_borrow(|c| c.get(&site).cloned()).filter(|c| !matches!(c, Chosen::None(at) if at.elapsed() > Duration::from_secs(20))) {
        return reply(&done, &c);
    }
    let first = WAITING.with_borrow_mut(|w| {
        let l = w.entry(site.clone()).or_default();
        l.push(done);
        l.len() == 1
    });
    if !first {
        return;
    }
    let found = identities(msg_send![space, distinguishedNames]);
    crate::log::line("page", format!("{host} asked for a certificate: {} on this Mac fit", found.len()));
    if found.is_empty() {
        return finish(&site, None);
    }
    let names = found.iter().map(|i| name(i)).collect();
    choose(view, &host, names, move |n| finish(&site, n.and_then(|n| found.get(n).cloned())));
}

/// Which certificate to show to a site. A page out of sight (an agent's or a background tab) goes on without one.
/// # Safety
/// On the main thread, with a live view.
pub unsafe fn choose(view: *mut AnyObject, host: &str, names: Vec<String>, answer: impl FnOnce(Option<usize>) + 'static) {
    let names = told_apart(names); // the menu drops the second of two that are alike
    if crate::platform::test_windows().as_deref() == Some("unseen") {
        let pick = std::env::var("VALERIE_TEST_CERTIFICATE").ok().and_then(|y| names.iter().position(|n| !y.is_empty() && n.starts_with(&y)));
        return answer(pick);
    }
    let window: *mut AnyObject = msg_send![view, window];
    let hidden: bool = msg_send![view, isHiddenOrHasHiddenAncestor];
    if window.is_null() {
        return answer(None);
    }
    if !hidden {
        return ask(window, host, &names, answer);
    }
    // A new page stays hidden until it first draws, and this one can't draw until it's answered: look once more.
    let (view, host, names) = (Retained::retain(view), host.to_string(), names);
    let held = RefCell::new(Some(answer));
    let later = block2::RcBlock::new(move |_timer: *mut AnyObject| {
        let (Some(answer), Some(view)) = (held.borrow_mut().take(), view.as_ref()) else { return };
        let window: *mut AnyObject = msg_send![&**view, window];
        let hidden: bool = msg_send![&**view, isHiddenOrHasHiddenAncestor];
        if hidden || window.is_null() {
            crate::log::line("page", format!("{host} asked for a certificate in a tab out of sight: it got none"));
            answer(None);
        } else {
            ask(window, &host, &names, answer);
        }
    });
    let _: *mut AnyObject = msg_send![class!(NSTimer), scheduledTimerWithTimeInterval: 1.3f64, repeats: false, block: &*later];
}

unsafe fn ask(window: *mut AnyObject, host: &str, names: &[String], answer: impl FnOnce(Option<usize>) + 'static) {
    let alert: *mut AnyObject = msg_send![class!(NSAlert), new];
    let Some(alert) = Retained::from_raw(alert) else { return answer(None) };
    let _: () = msg_send![&*alert, setMessageText: &*NSString::from_str(&format!("{} wants to know who you are", host.trim_start_matches("www.")))];
    let _: () = msg_send![&*alert, setInformativeText: &*NSString::from_str("Choose the certificate to sign in with. The site sees the name in it.")];
    for b in ["Continue", "Cancel"] {
        let _: *mut AnyObject = msg_send![&*alert, addButtonWithTitle: &*NSString::from_str(b)];
    }
    let list: *mut AnyObject = msg_send![class!(NSPopUpButton), alloc];
    let list: *mut AnyObject = msg_send![list, initWithFrame: NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(320.0, 26.0)), pullsDown: false];
    let Some(list) = Retained::from_raw(list) else { return answer(None) };
    for n in names {
        let _: () = msg_send![&*list, addItemWithTitle: &*NSString::from_str(n)];
    }
    let _: () = msg_send![&*alert, setAccessoryView: &*list];
    let answer = RefCell::new(Some(answer));
    let block = block2::RcBlock::new(move |code: isize| {
        let Some(answer) = answer.borrow_mut().take() else { return };
        let n: isize = msg_send![&*list, indexOfSelectedItem];
        answer((code == 1000 && n >= 0).then_some(n as usize));
    });
    let _: () = msg_send![&*alert, beginSheetModalForWindow: window, completionHandler: &*block];
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_are_read_and_told_apart() {
        // C=US, CN="Test CA"
        let der = [0x30, 0x1f, 0x31, 11, 0x30, 9, 6, 3, 0x55, 4, 6, 0x13, 2, b'U', b'S', 0x31, 16, 0x30, 14, 6, 3, 0x55, 4, 3, 12, 7, b'T', b'e', b's', b't', b' ', b'C', b'A'];
        assert_eq!(common_name(&der).as_deref(), Some("Test CA"));
        assert_eq!(common_name(&der[..28]), None);
        assert_eq!(common_name(&[]), None);
        assert_eq!(told_apart(vec!["Me".into(), "You".into(), "Me".into()]), ["Me", "You", "Me – 2"]);
    }
}
//! Sites that ask for a certificate of yours (company sign-in, smart cards): WebKit leaves the choice to the browser, and
//! without one such a site only ever says no. The certificates are the Keychain's own; Valerie never reads their keys.
use objc2::runtime::AnyObject;
use objc2::{class, msg_send, rc::Retained};
use objc2_foundation::{NSPoint, NSRect, NSSize, NSString};
use std::{
    cell::RefCell,
    collections::HashMap,
    ffi::c_void,
    time::{Duration, Instant},
};

type Done = block2::RcBlock<dyn Fn(isize, *mut AnyObject)>;

/// What was chosen for a site, until Valerie quits. "None" holds for a short while only, so that one page's many requests
/// ask once and a reload asks again.
#[derive(Clone)]
enum Chosen {
    Identity(Retained<AnyObject>),
    None(Instant),
}

thread_local! {
    static CHOSEN: RefCell<HashMap<String, Chosen>> = RefCell::new(HashMap::new());
    /// Requests that wait for the same question.
    static WAITING: RefCell<HashMap<String, Vec<Done>>> = RefCell::new(HashMap::new());
}

#[link(name = "Security", kind = "framework")]
extern "C" {
    static kSecClass: *const AnyObject;
    static kSecClassIdentity: *const AnyObject;
    static kSecReturnRef: *const AnyObject;
    static kSecMatchLimit: *const AnyObject;
    static kSecMatchLimitAll: *const AnyObject;
    static kSecMatchIssuers: *const AnyObject;
    static kSecMatchPolicy: *const AnyObject;
    static kSecMatchSearchList: *const AnyObject;
    fn SecItemCopyMatching(query: *const AnyObject, result: *mut *mut AnyObject) -> i32;
    fn SecPolicyCreateSSL(server: u8, hostname: *const AnyObject) -> *mut AnyObject;
    fn SecIdentityCopyCertificate(identity: *const AnyObject, out: *mut *mut AnyObject) -> i32;
    fn SecCertificateCopySubjectSummary(cert: *const AnyObject) -> *mut NSString;
    fn SecCertificateCopyNormalizedIssuerSequence(cert: *const AnyObject) -> *mut AnyObject;
    fn SecKeychainOpen(path: *const std::ffi::c_char, out: *mut *mut AnyObject) -> i32;
}

/// The certificates with a key that this Mac holds and that the site's list of issuers allows (an empty list allows all).
unsafe fn identities(issuers: *mut AnyObject) -> Vec<Retained<AnyObject>> {
    let q: *mut AnyObject = msg_send![class!(NSMutableDictionary), dictionary];
    let yes: *mut AnyObject = msg_send![class!(NSNumber), numberWithBool: true];
    let mut put = |k: *const AnyObject, v: *const AnyObject| {
        let _: () = msg_send![q, setObject: v, forKey: k];
    };
    put(kSecClass, kSecClassIdentity);
    put(kSecReturnRef, yes);
    put(kSecMatchLimit, kSecMatchLimitAll);
    if let Some(policy) = Retained::from_raw(SecPolicyCreateSSL(0, std::ptr::null())) {
        put(kSecMatchPolicy, Retained::as_ptr(&policy));
    }
    let n: usize = if issuers.is_null() { 0 } else { msg_send![issuers, count] };
    if n > 0 {
        put(kSecMatchIssuers, issuers);
    }
    // A test brings its own keychain, so it never touches the one of whoever uses this Mac.
    if crate::platform::test_windows().is_some() {
        let Some(path) = std::env::var("VALERIE_TEST_KEYCHAIN").ok().and_then(|p| std::ffi::CString::new(p).ok()) else { return Vec::new() };
        let mut keychain = std::ptr::null_mut();
        SecKeychainOpen(path.as_ptr(), &mut keychain);
        let Some(keychain) = Retained::from_raw(keychain) else { return Vec::new() };
        let list: *mut AnyObject = msg_send![class!(NSArray), arrayWithObject: &*keychain];
        put(kSecMatchSearchList, list);
    }
    let mut out = std::ptr::null_mut();
    if SecItemCopyMatching(q, &mut out) != 0 {
        return Vec::new();
    }
    let Some(found) = Retained::from_raw(out) else { return Vec::new() };
    let n: usize = msg_send![&*found, count];
    (0..n)
        .filter_map(|i| {
            let one: *mut AnyObject = msg_send![&*found, objectAtIndex: i];
            Retained::retain(one)
        })
        .collect()
}

/// "Name (issued by Issuer)", and the same name twice gets a number.
fn told_apart(names: Vec<String>) -> Vec<String> {
    let mut seen: HashMap<String, usize> = HashMap::new();
    names
        .into_iter()
        .map(|n| {
            let k = seen.entry(n.clone()).or_default();
            *k += 1;
            if *k == 1 { n } else { format!("{n} – {k}") }
        })
        .collect()
}

unsafe fn name(identity: &AnyObject) -> String {
    let mut cert = std::ptr::null_mut();
    SecIdentityCopyCertificate(identity, &mut cert);
    let Some(cert) = Retained::from_raw(cert) else { return "Certificate".into() };
    let subject = Retained::from_raw(SecCertificateCopySubjectSummary(&*cert)).map(|s| s.to_string()).unwrap_or_else(|| "Certificate".into());
    let issuer = Retained::from_raw(SecCertificateCopyNormalizedIssuerSequence(&*cert)).and_then(|d| {
        let (len, bytes): (usize, *const u8) = (msg_send![&*d, length], msg_send![&*d, bytes]);
        (len > 0).then(|| common_name(std::slice::from_raw_parts(bytes, len))).flatten()
    });
    match issuer {
        Some(i) => format!("{subject} (issued by {i})"),
        None => subject,
    }
}

/// The common name (2.5.4.3) in a DER-encoded name.
fn common_name(der: &[u8]) -> Option<String> {
    const CN: [u8; 5] = [6, 3, 0x55, 4, 3];
    let at = der.windows(5).rposition(|w| w == CN)? + 5;
    let len = *der.get(at + 1).filter(|l| **l < 0x80)? as usize;
    let text = String::from_utf8_lossy(der.get(at + 2..at + 2 + len)?).trim().to_string();
    (!text.is_empty()).then_some(text)
}

unsafe fn finish(site: &str, identity: Option<Retained<AnyObject>>) {
    let choice = match &identity {
        Some(i) => Chosen::Identity(i.clone()),
        None => Chosen::None(Instant::now()),
    };
    CHOSEN.with_borrow_mut(|c| c.insert(site.to_string(), choice.clone()));
    for done in WAITING.with_borrow_mut(|w| w.remove(site)).unwrap_or_default() {
        reply(&done, &choice);
    }
}

unsafe fn reply(done: &Done, choice: &Chosen) {
    match choice {
        // 1 = kept until Valerie quits.
        Chosen::Identity(i) => {
            let cred: *mut AnyObject = msg_send![class!(NSURLCredential), credentialWithIdentity: Retained::as_ptr(i) as *mut c_void, certificates: std::ptr::null_mut::<AnyObject>(), persistence: 1usize];
            done.call((0, cred));
        }
        // Use "nothing": the site is told that there's no certificate.
        Chosen::None(_) => done.call((0, std::ptr::null_mut())),
    }
}

/// A page in WebKit asked (`space` is its NSURLProtectionSpace).
/// # Safety
/// On the main thread, with a live view and protection space.
pub unsafe fn asked(view: *mut AnyObject, space: *mut AnyObject, done: Done) {
    let host: *mut NSString = msg_send![space, host];
    let host = if host.is_null() { String::new() } else { (*host).to_string() };
    let port: isize = msg_send![space, port];
    let site = format!("{host}:{port}");
    if let Some(c) = CHOSEN.with_borrow(|c| c.get(&site).cloned()).filter(|c| !matches!(c, Chosen::None(at) if at.elapsed() > Duration::from_secs(20))) {
        return reply(&done, &c);
    }
    let first = WAITING.with_borrow_mut(|w| {
        let l = w.entry(site.clone()).or_default();
        l.push(done);
        l.len() == 1
    });
    if !first {
        return;
    }
    let found = identities(msg_send![space, distinguishedNames]);
    crate::log::line("page", format!("{host} asked for a certificate: {} on this Mac fit", found.len()));
    if found.is_empty() {
        return finish(&site, None);
    }
    let names = found.iter().map(|i| name(i)).collect();
    choose(view, &host, names, move |n| finish(&site, n.and_then(|n| found.get(n).cloned())));
}

/// Which certificate to show to a site. A page out of sight (an agent's or a background tab) goes on without one.
/// # Safety
/// On the main thread, with a live view.
pub unsafe fn choose(view: *mut AnyObject, host: &str, names: Vec<String>, answer: impl FnOnce(Option<usize>) + 'static) {
    let names = told_apart(names); // the menu drops the second of two that are alike
    if crate::platform::test_windows().as_deref() == Some("unseen") {
        let pick = std::env::var("VALERIE_TEST_CERTIFICATE").ok().and_then(|y| names.iter().position(|n| !y.is_empty() && n.starts_with(&y)));
        return answer(pick);
    }
    let window: *mut AnyObject = msg_send![view, window];
    let hidden: bool = msg_send![view, isHiddenOrHasHiddenAncestor];
    if window.is_null() {
        return answer(None);
    }
    if !hidden {
        return ask(window, host, &names, answer);
    }
    // A new page stays hidden until it first draws, and this one can't draw until it's answered: look once more.
    let (view, host, names) = (Retained::retain(view), host.to_string(), names);
    let held = RefCell::new(Some(answer));
    let later = block2::RcBlock::new(move |_timer: *mut AnyObject| {
        let (Some(answer), Some(view)) = (held.borrow_mut().take(), view.as_ref()) else { return };
        let window: *mut AnyObject = msg_send![&**view, window];
        let hidden: bool = msg_send![&**view, isHiddenOrHasHiddenAncestor];
        if hidden || window.is_null() {
            crate::log::line("page", format!("{host} asked for a certificate in a tab out of sight: it got none"));
            answer(None);
        } else {
            ask(window, &host, &names, answer);
        }
    });
    let _: *mut AnyObject = msg_send![class!(NSTimer), scheduledTimerWithTimeInterval: 1.3f64, repeats: false, block: &*later];
}

unsafe fn ask(window: *mut AnyObject, host: &str, names: &[String], answer: impl FnOnce(Option<usize>) + 'static) {
    let alert: *mut AnyObject = msg_send![class!(NSAlert), new];
    let Some(alert) = Retained::from_raw(alert) else { return answer(None) };
    let _: () = msg_send![&*alert, setMessageText: &*NSString::from_str(&format!("{} wants to know who you are", host.trim_start_matches("www.")))];
    let _: () = msg_send![&*alert, setInformativeText: &*NSString::from_str("Choose the certificate to sign in with. The site sees the name in it.")];
    for b in ["Continue", "Cancel"] {
        let _: *mut AnyObject = msg_send![&*alert, addButtonWithTitle: &*NSString::from_str(b)];
    }
    let list: *mut AnyObject = msg_send![class!(NSPopUpButton), alloc];
    let list: *mut AnyObject = msg_send![list, initWithFrame: NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(320.0, 26.0)), pullsDown: false];
    let Some(list) = Retained::from_raw(list) else { return answer(None) };
    for n in names {
        let _: () = msg_send![&*list, addItemWithTitle: &*NSString::from_str(n)];
    }
    let _: () = msg_send![&*alert, setAccessoryView: &*list];
    let answer = RefCell::new(Some(answer));
    let block = block2::RcBlock::new(move |code: isize| {
        let Some(answer) = answer.borrow_mut().take() else { return };
        let n: isize = msg_send![&*list, indexOfSelectedItem];
        answer((code == 1000 && n >= 0).then_some(n as usize));
    });
    let _: () = msg_send![&*alert, beginSheetModalForWindow: window, completionHandler: &*block];
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_are_read_and_told_apart() {
        // C=US, CN="Test CA"
        let der = [0x30, 0x1f, 0x31, 11, 0x30, 9, 6, 3, 0x55, 4, 6, 0x13, 2, b'U', b'S', 0x31, 16, 0x30, 14, 6, 3, 0x55, 4, 3, 12, 7, b'T', b'e', b's', b't', b' ', b'C', b'A'];
        assert_eq!(common_name(&der).as_deref(), Some("Test CA"));
        assert_eq!(common_name(&der[..28]), None);
        assert_eq!(common_name(&[]), None);
        assert_eq!(told_apart(vec!["Me".into(), "You".into(), "Me".into()]), ["Me", "You", "Me – 2"]);
    }
}
