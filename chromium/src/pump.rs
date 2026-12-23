//! Chromium's work runs on Valerie's own main loop: Chromium says when it next has something to do, and one timer
//! wakes for it. Nothing runs while it has nothing to do.
use std::cell::Cell;
use std::ffi::c_void;
use std::sync::atomic::{AtomicPtr, Ordering::SeqCst};

#[repr(C)]
struct TimerContext {
    version: isize,
    info: *mut c_void,
    retain: *const c_void,
    release: *const c_void,
    describe: *const c_void,
}

#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    static kCFRunLoopCommonModes: *const c_void;
    static kCFRunLoopDefaultMode: *const c_void;
    fn CFRunLoopRunInMode(mode: *const c_void, seconds: f64, return_after_one: bool) -> i32;
    fn CFRunLoopGetMain() -> *mut c_void;
    fn CFRunLoopAddTimer(run_loop: *mut c_void, timer: *mut c_void, mode: *const c_void);
    fn CFRunLoopTimerCreate(alloc: *const c_void, fire: f64, interval: f64, flags: u64, order: isize, call: extern "C" fn(*mut c_void, *mut c_void), context: *mut TimerContext) -> *mut c_void;
    fn CFRunLoopTimerSetNextFireDate(timer: *mut c_void, fire: f64);
    fn CFRunLoopTimerInvalidate(timer: *mut c_void);
    fn CFAbsoluteTimeGetCurrent() -> f64;
}

/// A safety net, in milliseconds: Chromium asks for each wake-up itself, so this only matters if it forgets one.
const LONGEST_WAIT: i64 = 1000;
const NEVER: f64 = 1.0e10;

static TIMER: AtomicPtr<c_void> = AtomicPtr::new(std::ptr::null_mut());
thread_local!(static WORKING: Cell<bool> = const { Cell::new(false) });

extern "C" fn fire(_: *mut c_void, _: *mut c_void) {
    work();
}

pub fn work() {
    if WORKING.with(|w| w.replace(true)) {
        return schedule(1); // already inside Chromium's work (a dialog's own loop): come back in a moment
    }
    schedule(LONGEST_WAIT);
    cef::do_message_loop_work();
    WORKING.with(|w| w.set(false));
}

/// Once, on the main thread, before Chromium starts.
pub fn start() {
    let mut context = TimerContext { version: 0, info: std::ptr::null_mut(), retain: std::ptr::null(), release: std::ptr::null(), describe: std::ptr::null() };
    unsafe {
        let t = CFRunLoopTimerCreate(std::ptr::null(), CFAbsoluteTimeGetCurrent() + NEVER, NEVER, 0, 0, fire, &mut context);
        CFRunLoopAddTimer(CFRunLoopGetMain(), t, kCFRunLoopCommonModes);
        TIMER.store(t, SeqCst);
    }
}

/// From any thread: do Chromium's work in this many milliseconds.
pub fn schedule(delay_ms: i64) {
    let t = TIMER.load(SeqCst);
    if !t.is_null() {
        unsafe { CFRunLoopTimerSetNextFireDate(t, CFAbsoluteTimeGetCurrent() + delay_ms.clamp(0, LONGEST_WAIT) as f64 / 1000.0) };
    }
}

pub fn stop() {
    let t = TIMER.swap(std::ptr::null_mut(), SeqCst);
    if !t.is_null() {
        unsafe { CFRunLoopTimerInvalidate(t) };
    }
}

/// Runs the main loop for this many seconds, for the moment when Valerie waits for Chromium to end.
pub fn let_the_loop_run(seconds: f64) {
    unsafe { CFRunLoopRunInMode(kCFRunLoopDefaultMode, seconds, false) };
}
