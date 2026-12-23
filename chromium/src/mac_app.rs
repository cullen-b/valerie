//! Chromium asks the app object whether it's in the middle of handling an event. Valerie's app object comes from tao
//! and can't say, so it's taught to when Chromium starts: until then nothing about it changes.
use objc2::ffi;
use objc2::runtime::{AnyClass, AnyObject, AnyProtocol, Bool, Imp, Sel};
use objc2::{class, msg_send, sel};
use std::sync::atomic::{AtomicBool, AtomicPtr, Ordering::Relaxed};

static HANDLING: AtomicBool = AtomicBool::new(false);
static SEND: AtomicPtr<()> = AtomicPtr::new(std::ptr::null_mut());

extern "C-unwind" fn is_handling(_: *mut AnyObject, _: Sel) -> Bool {
    Bool::new(HANDLING.load(Relaxed))
}

extern "C-unwind" fn set_handling(_: *mut AnyObject, _: Sel, on: Bool) {
    HANDLING.store(on.as_bool(), Relaxed);
}

unsafe extern "C-unwind" fn send_event(this: *mut AnyObject, sel: Sel, event: *mut AnyObject) {
    let before = HANDLING.swap(true, Relaxed);
    let original = SEND.load(Relaxed);
    if !original.is_null() {
        let original: unsafe extern "C-unwind" fn(*mut AnyObject, Sel, *mut AnyObject) = std::mem::transmute(original);
        original(this, sel, event);
    }
    HANDLING.store(before, Relaxed);
}

/// After the framework is loaded (it defines the protocols), before Chromium starts.
pub fn prepare() {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| unsafe {
        let app: *mut AnyObject = msg_send![class!(NSApplication), sharedApplication];
        let cls = (*app).class() as *const AnyClass as *mut AnyClass;
        ffi::class_addMethod(cls, sel!(isHandlingSendEvent), std::mem::transmute::<*const (), Imp>(is_handling as *const ()), c"B@:".as_ptr());
        ffi::class_addMethod(cls, sel!(setHandlingSendEvent:), std::mem::transmute::<*const (), Imp>(set_handling as *const ()), c"v@:B".as_ptr());
        for name in [c"CrAppProtocol", c"CrAppControlProtocol", c"CefAppProtocol"] {
            if let Some(p) = AnyProtocol::get(name) {
                ffi::class_addProtocol(cls, p);
            }
        }
        if let Some(m) = (*cls).instance_method(sel!(sendEvent:)) {
            SEND.store(m.implementation() as *mut (), Relaxed);
            let new = std::mem::transmute::<*const (), Imp>(send_event as *const ());
            // On tao's own class when it has one, else added there, so NSApplication itself stays as it is.
            if !ffi::class_addMethod(cls, sel!(sendEvent:), new, c"v@:@".as_ptr()).as_bool() {
                m.set_implementation(new);
            }
        }
    });
}

/// Chromium puts its own menu bar and app delegate in place as it starts. Runs `f` and puts Valerie's back.
pub fn keeping_menu_and_delegate<R>(f: impl FnOnce() -> R) -> R {
    unsafe {
        let app: *mut AnyObject = msg_send![class!(NSApplication), sharedApplication];
        let menu: Option<objc2::rc::Retained<AnyObject>> = msg_send![app, mainMenu];
        let delegate: Option<objc2::rc::Retained<AnyObject>> = msg_send![app, delegate];
        let policy: isize = msg_send![app, activationPolicy];
        let r = f();
        let _: () = msg_send![app, setMainMenu: menu.as_deref()];
        let _: () = msg_send![app, setDelegate: delegate.as_deref()];
        let _: bool = msg_send![app, setActivationPolicy: policy];
        r
    }
}

#[repr(C)]
struct DlInfo {
    file: *const std::ffi::c_char,
    base: *mut std::ffi::c_void,
    name: *const std::ffi::c_char,
    address: *mut std::ffi::c_void,
}

extern "C" {
    fn backtrace(frames: *mut *mut std::ffi::c_void, count: i32) -> i32;
    fn _dyld_image_count() -> u32;
    fn _dyld_get_image_name(index: u32) -> *const std::ffi::c_char;
    fn _dyld_get_image_header(index: u32) -> *const std::ffi::c_void;
    fn dladdr(address: *const std::ffi::c_void, info: *mut DlInfo) -> i32;
}

static MAIN_BUNDLE: AtomicPtr<()> = AtomicPtr::new(std::ptr::null_mut());
static OWN_BUNDLE: AtomicPtr<AnyObject> = AtomicPtr::new(std::ptr::null_mut());
static FRAMEWORK: AtomicPtr<std::ffi::c_void> = AtomicPtr::new(std::ptr::null_mut());

/// The image (program or library) an address belongs to.
fn image_of(address: *const std::ffi::c_void) -> *mut std::ffi::c_void {
    let mut info = DlInfo { file: std::ptr::null(), base: std::ptr::null_mut(), name: std::ptr::null(), address: std::ptr::null_mut() };
    if unsafe { dladdr(address, &mut info) } == 0 { std::ptr::null_mut() } else { info.base }
}

/// Chromium's own library. It's loaded privately, so its symbols can't be looked up from here; its file name can.
fn framework_image() -> *mut std::ffi::c_void {
    (0..unsafe { _dyld_image_count() })
        .find(|i| {
            let name = unsafe { _dyld_get_image_name(*i) };
            !name.is_null() && unsafe { std::ffi::CStr::from_ptr(name) }.to_bytes().ends_with(b"/Chromium Embedded Framework")
        })
        .map_or(std::ptr::null_mut(), |i| unsafe { _dyld_get_image_header(i) } as *mut _)
}

#[inline(never)]
unsafe extern "C-unwind" fn main_bundle(cls: *mut AnyObject, sel: Sel) -> *mut AnyObject {
    let mut frames = [std::ptr::null_mut(); 2];
    if backtrace(frames.as_mut_ptr(), 2) == 2 && image_of(frames[1]) == FRAMEWORK.load(Relaxed) {
        return OWN_BUNDLE.load(Relaxed);
    }
    let original: unsafe extern "C-unwind" fn(*mut AnyObject, Sel) -> *mut AnyObject = std::mem::transmute(MAIN_BUNDLE.load(Relaxed));
    original(cls, sel)
}

/// Chromium's sandbox lets its processes read the app they belong to and nothing else, and it takes that to be the app
/// that's running: Valerie, which doesn't hold Chromium's files. When Chromium's own code asks for the main app it gets
/// the component's, as if it ran by itself; everybody else still gets Valerie. The sandbox stays on this way.
pub fn use_own_bundle(app: &str) {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| unsafe {
        let path = objc2_foundation::NSString::from_str(app);
        let own: Option<objc2::rc::Retained<AnyObject>> = msg_send![class!(NSBundle), bundleWithPath: &*path];
        let Some(own) = own else { return };
        OWN_BUNDLE.store(objc2::rc::Retained::into_raw(own), Relaxed); // for good
        FRAMEWORK.store(framework_image(), Relaxed);
        if let Some(m) = class!(NSBundle).class_method(sel!(mainBundle)) {
            MAIN_BUNDLE.store(m.implementation() as *mut (), Relaxed);
            m.set_implementation(std::mem::transmute::<*const (), Imp>(main_bundle as *const ()));
        }
    });
}
