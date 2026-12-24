//! Room for Chromium's memory allocator, made before any thread starts. When its library loads, Chromium puts its own malloc
//! zone in front of the system's. To do that it takes the system's zone out of the list for a moment, and any thread that
//! frees memory just then ends the app ("pointer being freed was not allocated"). Chromium's own programs start by putting
//! a stand-in in front; its allocator finds that one by name and swaps it alone. This is that stand-in: the same as
//! base/allocator/early_zone_registration_apple.cc in Chromium.
use std::ffi::{c_char, c_int, c_uint, c_void, CStr};
use std::sync::atomic::{AtomicPtr, Ordering::Relaxed};

type Ptr = *mut c_void;
type Zone = *mut MallocZone;

/// malloc_zone_t in <malloc/malloc.h>, up to version 13.
#[repr(C)]
struct MallocZone {
    reserved: [Ptr; 2],
    size: Option<unsafe extern "C" fn(Zone, *const c_void) -> usize>,
    malloc: Option<unsafe extern "C" fn(Zone, usize) -> Ptr>,
    calloc: Option<unsafe extern "C" fn(Zone, usize, usize) -> Ptr>,
    valloc: Option<unsafe extern "C" fn(Zone, usize) -> Ptr>,
    free: Option<unsafe extern "C" fn(Zone, Ptr)>,
    realloc: Option<unsafe extern "C" fn(Zone, Ptr, usize) -> Ptr>,
    destroy: Option<unsafe extern "C" fn(Zone)>,
    name: *const c_char,
    batch_malloc: Option<unsafe extern "C" fn(Zone, usize, *mut Ptr, c_uint) -> c_uint>,
    batch_free: Option<unsafe extern "C" fn(Zone, *mut Ptr, c_uint)>,
    introspect: *mut Introspect,
    version: c_uint,
    memalign: Option<unsafe extern "C" fn(Zone, usize, usize) -> Ptr>,
    free_definite_size: Option<unsafe extern "C" fn(Zone, Ptr, usize)>,
    pressure_relief: Option<unsafe extern "C" fn(Zone, usize) -> usize>,
    claimed_address: Option<unsafe extern "C" fn(Zone, Ptr) -> c_int>,
    try_free_default: Option<unsafe extern "C" fn(Zone, Ptr)>,
    /// What later versions added; `version` says that it isn't there.
    later: [usize; 16],
}

/// malloc_introspection_t.
#[repr(C)]
struct Introspect {
    enumerator: Option<unsafe extern "C" fn(c_uint, Ptr, c_uint, usize, Ptr, Ptr) -> c_int>,
    good_size: Option<unsafe extern "C" fn(Zone, usize) -> usize>,
    check: Option<unsafe extern "C" fn(Zone) -> c_int>,
    print: Option<unsafe extern "C" fn(Zone, c_int)>,
    log: Option<unsafe extern "C" fn(Zone, Ptr)>,
    force_lock: Option<unsafe extern "C" fn(Zone)>,
    force_unlock: Option<unsafe extern "C" fn(Zone)>,
    statistics: Option<unsafe extern "C" fn(Zone, Ptr)>,
    zone_locked: Option<unsafe extern "C" fn(Zone) -> c_int>,
    enable_discharge_checking: Option<unsafe extern "C" fn(Zone) -> c_int>,
    disable_discharge_checking: Option<unsafe extern "C" fn(Zone)>,
    discharge: Option<unsafe extern "C" fn(Zone, Ptr)>,
    enumerate_discharged: Ptr,
    reinit_lock: Option<unsafe extern "C" fn(Zone)>,
    print_task: Ptr,
    task_statistics: Ptr,
    zone_type: c_uint,
    later: [usize; 8],
}

extern "C" {
    static mach_task_self_: c_uint;
    fn malloc_default_purgeable_zone() -> Zone;
    fn malloc_get_all_zones(task: c_uint, reader: Ptr, zones: *mut *mut Zone, count: *mut c_uint) -> c_int;
    fn malloc_zone_register(zone: Zone);
    fn malloc_zone_unregister(zone: Zone);
    fn clock_gettime_nsec_np(clock: c_uint) -> u64;
}

const PROCESS_CPU_TIME: c_uint = 12;

/// The names that Chromium's allocator looks for.
const STAND_IN: &CStr = c"DelegatingDefaultZoneForPartitionAlloc";
const CHROMIUM: &CStr = c"PartitionAlloc";

/// The system's zone, which does all the work.
static SYSTEM: AtomicPtr<MallocZone> = AtomicPtr::new(std::ptr::null_mut());

fn system() -> &'static MallocZone {
    unsafe { &*SYSTEM.load(Relaxed) }
}

macro_rules! pass_on {
    ($name:ident, ($($a:ident: $t:ty),*) $(-> $r:ty)?) => {
        unsafe extern "C" fn $name(_: Zone, $($a: $t),*) $(-> $r)? {
            system().$name.unwrap()(SYSTEM.load(Relaxed), $($a),*)
        }
    };
}
pass_on!(malloc, (size: usize) -> Ptr);
pass_on!(calloc, (n: usize, size: usize) -> Ptr);
pass_on!(valloc, (size: usize) -> Ptr);
pass_on!(realloc, (p: Ptr, size: usize) -> Ptr);
pass_on!(memalign, (align: usize, size: usize) -> Ptr);
pass_on!(batch_malloc, (size: usize, out: *mut Ptr, n: c_uint) -> c_uint);
pass_on!(batch_free, (all: *mut Ptr, n: c_uint));
pass_on!(free, (p: Ptr));
pass_on!(free_definite_size, (p: Ptr, size: usize));
pass_on!(try_free_default, (p: Ptr));

/// "Is this yours?" Never: the system's zone, further down the list, says yes and frees it.
unsafe extern "C" fn size(_: Zone, _: *const c_void) -> usize {
    0
}
unsafe extern "C" fn pressure_relief(_: Zone, _: usize) -> usize {
    0
}
unsafe extern "C" fn good_size(_: Zone, size: usize) -> usize {
    (*system().introspect).good_size.unwrap()(SYSTEM.load(Relaxed), size)
}
unsafe extern "C" fn enumerator(_: c_uint, _: Ptr, _: c_uint, _: usize, _: Ptr, _: Ptr) -> c_int {
    0
}
unsafe extern "C" fn yes(_: Zone) -> c_int {
    1
}
unsafe extern "C" fn no(_: Zone) -> c_int {
    0
}
unsafe extern "C" fn nothing(_: Zone) {}
unsafe extern "C" fn nothing_with(_: Zone, _: Ptr) {}
unsafe extern "C" fn print(_: Zone, _: c_int) {}

unsafe fn zones() -> &'static [Zone] {
    let (mut all, mut n) = (std::ptr::null_mut(), 0);
    if malloc_get_all_zones(mach_task_self_, std::ptr::null_mut(), &mut all, &mut n) != 0 || all.is_null() {
        return &[];
    }
    std::slice::from_raw_parts(all, n as usize)
}

unsafe fn is(zone: Zone, name: &CStr) -> bool {
    !(*zone).name.is_null() && CStr::from_ptr((*zone).name) == name
}

/// Puts the stand-in in front. Only for the start of `main`: this very step isn't safe beside other threads.
pub fn register() {
    unsafe {
        let purgeable = malloc_default_purgeable_zone();
        let all = zones();
        let Some(&first) = all.first() else { return };
        if all.iter().any(|z| is(*z, STAND_IN) || is(*z, CHROMIUM)) {
            return;
        }
        SYSTEM.store(first, Relaxed);
        let real = &*first;
        // libmalloc keeps the address, so these stay for good.
        let introspect = Box::leak(Box::new(Introspect {
            enumerator: Some(enumerator),
            good_size: Some(good_size),
            check: Some(yes),
            print: Some(print),
            log: Some(nothing_with),
            force_lock: Some(nothing),
            force_unlock: Some(nothing),
            statistics: Some(nothing_with),
            zone_locked: Some(no),
            enable_discharge_checking: Some(no),
            disable_discharge_checking: Some(nothing),
            discharge: Some(nothing_with),
            enumerate_discharged: std::ptr::null_mut(),
            reinit_lock: Some(nothing),
            print_task: std::ptr::null_mut(),
            task_statistics: std::ptr::null_mut(),
            zone_type: 0,
            later: [0; 8],
        }));
        let zone: Zone = Box::leak(Box::new(MallocZone {
            reserved: [std::ptr::null_mut(); 2],
            size: Some(size),
            malloc: Some(malloc),
            calloc: Some(calloc),
            valloc: Some(valloc),
            free: Some(free),
            realloc: Some(realloc),
            destroy: None,
            name: STAND_IN.as_ptr(),
            batch_malloc: real.batch_malloc.map(|_| batch_malloc as _),
            batch_free: real.batch_free.map(|_| batch_free as _),
            introspect,
            version: 13,
            memalign: real.memalign.map(|_| memalign as _),
            free_definite_size: real.free_definite_size.map(|_| free_definite_size as _),
            pressure_relief: Some(pressure_relief),
            claimed_address: None,
            try_free_default: (real.version >= 13).then_some(real.try_free_default).flatten().map(|_| try_free_default as _),
            later: [0; 16],
        }));
        // A new zone goes last, and one that's taken out leaves its place to the last. So: [stand-in, …, system's, purgeable].
        malloc_zone_register(zone);
        malloc_zone_unregister(first);
        malloc_zone_register(first);
        malloc_zone_unregister(purgeable);
        malloc_zone_register(purgeable);
    }
}

/// Before Chromium's library loads. Without the stand-in (Chromium was only just downloaded), it waits up to a second for a
/// moment in which Valerie's threads do next to nothing.
pub fn before_loading() {
    if unsafe { zones() }.first().is_some_and(|z| unsafe { is(*z, STAND_IN) }) {
        return;
    }
    let used = || unsafe { clock_gettime_nsec_np(PROCESS_CPU_TIME) } / 1000;
    let pause = std::time::Duration::from_millis(20);
    for _ in 0..50 {
        let was = used();
        std::thread::sleep(pause);
        if used() - was < 300 {
            return;
        }
    }
}
