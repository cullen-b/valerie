//! Chromium's work runs on Valerie's own main loop: Chromium says when it next has something to do. Work for now goes through
//! a run loop source, work for later through one timer. Nothing runs while it has nothing to do.
use std::cell::Cell;
use std::ffi::c_void;
use std::sync::atomic::{AtomicPtr, Ordering::SeqCst};
use std::sync::Mutex;

#[repr(C)]
struct TimerContext {
    version: isize,
    info: *mut c_void,
    retain: *const c_void,
    release: *const c_void,
    describe: *const c_void,
}

#[repr(C)]
struct SourceContext {
    version: isize,
    info: *mut c_void,
    retain: *const c_void,
    release: *const c_void,
    describe: *const c_void,
    equal: *const c_void,
    hash: *const c_void,
    schedule: *const c_void,
    cancel: *const c_void,
    perform: extern "C" fn(*mut c_void),
}

#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    static kCFRunLoopCommonModes: *const c_void;
    static kCFRunLoopDefaultMode: *const c_void;
    fn CFRunLoopRunInMode(mode: *const c_void, seconds: f64, return_after_one: bool) -> i32;
    fn CFRunLoopGetMain() -> *mut c_void;
    fn CFRunLoopWakeUp(run_loop: *mut c_void);
    fn CFRunLoopAddSource(run_loop: *mut c_void, source: *mut c_void, mode: *const c_void);
    fn CFRunLoopSourceCreate(alloc: *const c_void, order: isize, context: *mut SourceContext) -> *mut c_void;
    fn CFRunLoopSourceSignal(source: *mut c_void);
    fn CFRunLoopSourceInvalidate(source: *mut c_void);
    fn CFRunLoopAddTimer(run_loop: *mut c_void, timer: *mut c_void, mode: *const c_void);
    fn CFRunLoopTimerCreate(alloc: *const c_void, fire: f64, interval: f64, flags: u64, order: isize, call: extern "C" fn(*mut c_void, *mut c_void), context: *mut TimerContext) -> *mut c_void;
    fn CFRunLoopTimerSetNextFireDate(timer: *mut c_void, fire: f64);
    fn CFRunLoopTimerInvalidate(timer: *mut c_void);
    fn CFAbsoluteTimeGetCurrent() -> f64;
}

/// Chromium asks for each wake-up itself but forgets some (CEF's own example looks every 33 ms for that reason): look this often,
/// in milliseconds, while it has been busy, and only now and then once it's quiet.
const BUSY_WAIT: i64 = 25;
const LONGEST_WAIT: i64 = 1000;
/// Busy: it asked for something within this many seconds.
const BUSY_FOR: f64 = 0.5;
const NEVER: f64 = 1.0e10;

static TIMER: AtomicPtr<c_void> = AtomicPtr::new(std::ptr::null_mut());
static SOURCE: AtomicPtr<c_void> = AtomicPtr::new(std::ptr::null_mut());
/// When Chromium last asked.
static ASKED: Mutex<f64> = Mutex::new(0.0);
/// When the timer goes off next.
static NEXT: Mutex<f64> = Mutex::new(f64::MAX);
thread_local!(static WORKING: Cell<bool> = const { Cell::new(false) });

extern "C" fn fire(_: *mut c_void, _: *mut c_void) {
    *NEXT.lock().unwrap_or_else(|e| e.into_inner()) = f64::MAX;
    work();
}

extern "C" fn perform(_: *mut c_void) {
    work();
}

pub fn work() {
    if WORKING.with(|w| w.replace(true)) {
        return schedule(1); // already inside Chromium's work (a dialog's own loop): come back in a moment
    }
    let quiet = unsafe { CFAbsoluteTimeGetCurrent() } - *ASKED.lock().unwrap_or_else(|e| e.into_inner()) > BUSY_FOR;
    schedule(if quiet { LONGEST_WAIT } else { BUSY_WAIT });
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
        let none = std::ptr::null();
        let mut context = SourceContext { version: 0, info: std::ptr::null_mut(), retain: none, release: none, describe: none, equal: none, hash: none, schedule: none, cancel: none, perform };
        let s = CFRunLoopSourceCreate(std::ptr::null(), 0, &mut context);
        CFRunLoopAddSource(CFRunLoopGetMain(), s, kCFRunLoopCommonModes);
        SOURCE.store(s, SeqCst);
    }
}

/// Chromium has something to do in this many milliseconds. From any of its threads.
pub fn asked(delay_ms: i64) {
    // At the end of each turn it names its next task, however far off: that alone isn't being busy.
    if delay_ms <= BUSY_WAIT || !WORKING.with(Cell::get) {
        *ASKED.lock().unwrap_or_else(|e| e.into_inner()) = unsafe { CFAbsoluteTimeGetCurrent() };
    }
    schedule(delay_ms);
}

/// From any thread: do Chromium's work in this many milliseconds, or sooner if something asked for that already. (Its threads
/// ask independently, and a later time used to replace an earlier one.)
pub fn schedule(delay_ms: i64) {
    if delay_ms <= 0 {
        // Not the timer: this wakes the main loop at once.
        let s = SOURCE.load(SeqCst);
        if !s.is_null() {
            unsafe {
                CFRunLoopSourceSignal(s);
                CFRunLoopWakeUp(CFRunLoopGetMain());
            }
        }
        return;
    }
    let mut next = NEXT.lock().unwrap_or_else(|e| e.into_inner());
    let t = TIMER.load(SeqCst);
    let at = unsafe { CFAbsoluteTimeGetCurrent() } + delay_ms.min(LONGEST_WAIT) as f64 / 1000.0;
    if !t.is_null() && at < *next {
        *next = at;
        unsafe { CFRunLoopTimerSetNextFireDate(t, at) };
    }
}

pub fn stop() {
    let t = TIMER.swap(std::ptr::null_mut(), SeqCst);
    if !t.is_null() {
        unsafe { CFRunLoopTimerInvalidate(t) };
    }
    let s = SOURCE.swap(std::ptr::null_mut(), SeqCst);
    if !s.is_null() {
        unsafe { CFRunLoopSourceInvalidate(s) };
    }
}

/// Runs the main loop for this many seconds, for the moment when Valerie waits for Chromium to end.
pub fn let_the_loop_run(seconds: f64) {
    unsafe { CFRunLoopRunInMode(kCFRunLoopDefaultMode, seconds, false) };
}
