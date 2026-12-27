//! Files that another app only promises (a picture dragged out of Photos, an attachment out of Mail) on a page in Chromium. Chrome
//! takes only files that exist. So a stand-in file goes along while you drag, and on the drop the other app writes the real ones,
//! which the page then gets as a drop of ordinary files. Drags that Chrome takes itself stay as they are.
use objc2::rc::{Allocated, Retained};
use objc2::runtime::{AnyClass, AnyObject, Bool, Imp, Sel};
use objc2::{class, define_class, msg_send, sel, AnyThread, DefinedClass};
use objc2_foundation::{NSObject, NSPoint, NSString};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

type This = *mut AnyObject;

/// Photos may have to fetch an original from iCloud first.
const PATIENCE: Duration = Duration::from_secs(600);

struct Told {
    board: Retained<AnyObject>,
    at: NSPoint,
    mask: usize,
    number: isize,
    window: Option<Retained<AnyObject>>,
}

define_class!(
    // NSDraggingInfo as Chrome gets it. The system's own is only good until the drop ends.
    #[unsafe(super(NSObject))]
    #[name = "ValeriePromisedDrag"]
    #[ivars = Told]
    struct Drag;

    impl Drag {
        #[unsafe(method(draggingPasteboard))]
        fn board(&self) -> This {
            Retained::as_ptr(&self.ivars().board) as This
        }

        #[unsafe(method(draggingLocation))]
        fn at(&self) -> NSPoint {
            self.ivars().at
        }

        #[unsafe(method(draggedImageLocation))]
        fn image_at(&self) -> NSPoint {
            self.ivars().at
        }

        #[unsafe(method(draggingSourceOperationMask))]
        fn mask(&self) -> usize {
            self.ivars().mask
        }

        #[unsafe(method(draggingSequenceNumber))]
        fn number(&self) -> isize {
            self.ivars().number
        }

        #[unsafe(method(draggingDestinationWindow))]
        fn window(&self) -> This {
            self.ivars().window.as_ref().map_or(std::ptr::null_mut(), |w| Retained::as_ptr(w) as This)
        }

        #[unsafe(method(draggingSource))]
        fn source(&self) -> This {
            std::ptr::null_mut()
        }

        #[unsafe(method(draggedImage))]
        fn image(&self) -> This {
            std::ptr::null_mut()
        }

        #[unsafe(method(draggingFormation))]
        fn formation(&self) -> isize {
            0
        }

        #[unsafe(method(setDraggingFormation:))]
        fn set_formation(&self, _to: isize) {}

        #[unsafe(method(animatesToDestination))]
        fn animates(&self) -> bool {
            false
        }

        #[unsafe(method(setAnimatesToDestination:))]
        fn set_animates(&self, _to: bool) {}

        #[unsafe(method(numberOfValidItemsForDrop))]
        fn valid(&self) -> isize {
            1
        }

        #[unsafe(method(setNumberOfValidItemsForDrop:))]
        fn set_valid(&self, _to: isize) {}

        #[unsafe(method(springLoadingHighlight))]
        fn highlight(&self) -> isize {
            0
        }

        #[unsafe(method(resetSpringLoading))]
        fn reset(&self) {}
    }
);

/// `info` as Chrome is to see it: the same place, with these files.
unsafe fn with_files(info: This, files: &[PathBuf]) -> Retained<Drag> {
    let board: Retained<AnyObject> = msg_send![class!(NSPasteboard), pasteboardWithUniqueName];
    let list: Retained<AnyObject> = msg_send![class!(NSMutableArray), array];
    for f in files {
        let url: Retained<AnyObject> = msg_send![class!(NSURL), fileURLWithPath: &*NSString::from_str(&f.to_string_lossy())];
        let _: () = msg_send![&*list, addObject: &*url];
    }
    let _: bool = msg_send![&*board, writeObjects: &*list];
    let window: This = msg_send![info, draggingDestinationWindow];
    let told = Told {
        board,
        at: msg_send![info, draggingLocation],
        mask: msg_send![info, draggingSourceOperationMask],
        number: msg_send![info, draggingSequenceNumber],
        window: Retained::retain(window),
    };
    let new: Allocated<Drag> = Drag::alloc();
    msg_send![super(new.set_ivars(told)), init]
}

/// Chrome's own answers to a drag, and the types that it takes.
struct Own {
    entered: Imp,
    updated: Imp,
    exited: Imp,
    prepare: Imp,
    perform: Imp,
}

/// The drag that goes on over a page: its number and what Chrome sees instead.
struct Over {
    number: isize,
    shown: Retained<Drag>,
}

thread_local! {
    static OWN: std::cell::OnceCell<Own> = const { std::cell::OnceCell::new() };
    static OVER: std::cell::RefCell<Option<Over>> = const { std::cell::RefCell::new(None) };
    static TYPES: std::cell::RefCell<Option<Retained<AnyObject>>> = const { std::cell::RefCell::new(None) };
}

type Asks = unsafe extern "C-unwind" fn(This, Sel, This) -> usize;
type AsksBool = unsafe extern "C-unwind" fn(This, Sel, This) -> Bool;
type Tells = unsafe extern "C-unwind" fn(This, Sel, This);

unsafe fn entered(view: This, info: This) -> usize {
    OWN.with(|o| o.get().map_or(0, |o| std::mem::transmute::<Imp, Asks>(o.entered)(view, sel!(draggingEntered:), info)))
}

unsafe fn updated(view: This, info: This) -> usize {
    OWN.with(|o| o.get().map_or(0, |o| std::mem::transmute::<Imp, Asks>(o.updated)(view, sel!(draggingUpdated:), info)))
}

unsafe fn exited(view: This, info: This) {
    OWN.with(|o| if let Some(o) = o.get() { std::mem::transmute::<Imp, Tells>(o.exited)(view, sel!(draggingExited:), info) })
}

unsafe fn prepare(view: This, info: This) -> bool {
    OWN.with(|o| o.get().is_some_and(|o| std::mem::transmute::<Imp, AsksBool>(o.prepare)(view, sel!(prepareForDragOperation:), info).as_bool()))
}

unsafe fn perform(view: This, info: This) -> bool {
    OWN.with(|o| o.get().is_some_and(|o| std::mem::transmute::<Imp, AsksBool>(o.perform)(view, sel!(performDragOperation:), info).as_bool()))
}

fn raw(d: &Retained<Drag>) -> This {
    Retained::as_ptr(d) as This
}

/// The promises of a drag from another app that Chrome wouldn't take itself.
unsafe fn promises(info: This) -> Vec<Retained<AnyObject>> {
    let source: This = msg_send![info, draggingSource];
    let board: This = msg_send![info, draggingPasteboard];
    if !source.is_null() || board.is_null() {
        return vec![];
    }
    let taken: This = TYPES.with_borrow(|t| t.as_ref().map_or(std::ptr::null_mut(), |t| msg_send![board, availableTypeFromArray: &**t]));
    if !taken.is_null() {
        return vec![];
    }
    let kinds: Retained<AnyObject> = msg_send![class!(NSArray), arrayWithObject: class!(NSFilePromiseReceiver)];
    let found: This = msg_send![board, readObjectsForClasses: &*kinds, options: std::ptr::null_mut::<AnyObject>()];
    if found.is_null() {
        return vec![];
    }
    let count: usize = msg_send![found, count];
    (0..count).filter_map(|i| Retained::retain(msg_send![found, objectAtIndex: i])).collect()
}

/// "jpeg" for a promised picture, so the page hears of a picture while it's over it.
unsafe fn ending(promise: &AnyObject) -> String {
    let types: This = msg_send![promise, fileTypes];
    let first: This = if types.is_null() { types } else { msg_send![types, firstObject] };
    let kind: This = AnyClass::get(c"UTType").filter(|_| !first.is_null()).map_or(std::ptr::null_mut(), |c| msg_send![c, typeWithIdentifier: first]);
    let ending: Option<Retained<NSString>> = if kind.is_null() { None } else { msg_send![kind, preferredFilenameExtension] };
    ending.map(|e| format!(".{e}")).unwrap_or_default()
}

fn all_folders() -> PathBuf {
    std::env::temp_dir().join("valerie-drops")
}

/// A new folder for one drop. A page may read its files as late as when you send the form, so they stay until Valerie has quit.
fn folder() -> std::io::Result<PathBuf> {
    use std::os::unix::fs::DirBuilderExt;
    let dir = all_folders().join(std::process::id().to_string()).join(&crate::mcp::random_hex()[..12]);
    std::fs::DirBuilder::new().recursive(true).mode(0o700).create(&dir)?;
    Ok(dir)
}

/// The files that Valeries before this one were given.
fn clear_old(all: &Path) {
    extern "C" {
        fn kill(pid: i32, signal: i32) -> i32;
    }
    for d in std::fs::read_dir(all).into_iter().flatten().flatten() {
        let pid = d.file_name().to_string_lossy().parse::<i32>().ok().filter(|p| *p > 0);
        // One that belongs to somebody else runs too, and says no in another way (ESRCH, 3: there's none).
        let gone = |p: i32| unsafe { kill(p, 0) } != 0 && std::io::Error::last_os_error().raw_os_error() == Some(3);
        if pid.is_some_and(|p| p as u32 == std::process::id() || gone(p)) {
            let _ = std::fs::remove_dir_all(d.path());
        }
    }
}

unsafe fn stand_ins(info: This, promises: &[Retained<AnyObject>]) -> std::io::Result<Retained<Drag>> {
    let dir = folder()?;
    let mut files = vec![];
    for (i, p) in promises.iter().enumerate() {
        let f = dir.join(format!("file-{}{}", i + 1, ending(p)));
        std::fs::write(&f, b"")?;
        files.push(f);
    }
    Ok(with_files(info, &files))
}

unsafe extern "C-unwind" fn on_entered(view: This, _: Sel, info: This) -> usize {
    let promised = promises(info);
    if promised.is_empty() {
        OVER.set(None);
        return entered(view, info);
    }
    match stand_ins(info, &promised) {
        Ok(shown) => {
            let answer = entered(view, raw(&shown));
            OVER.set(Some(Over { number: msg_send![info, draggingSequenceNumber], shown }));
            answer
        }
        Err(e) => {
            crate::log::line("chromium", format!("couldn't get ready for a file that another app promises: {e}"));
            0
        }
    }
}

/// What Chrome saw of this drag, if that wasn't the drag itself.
unsafe fn shown(info: This) -> Option<Retained<Drag>> {
    let number: isize = msg_send![info, draggingSequenceNumber];
    OVER.with_borrow(|o| o.as_ref().filter(|o| o.number == number).map(|o| o.shown.clone()))
}

unsafe extern "C-unwind" fn on_updated(view: This, _: Sel, info: This) -> usize {
    let Some(was) = shown(info) else { return updated(view, info) };
    // The same files at the mouse's new place.
    let told = Told {
        board: was.ivars().board.clone(),
        at: msg_send![info, draggingLocation],
        mask: msg_send![info, draggingSourceOperationMask],
        number: was.ivars().number,
        window: was.ivars().window.clone(),
    };
    let new: Allocated<Drag> = Drag::alloc();
    let now: Retained<Drag> = msg_send![super(new.set_ivars(told)), init];
    let answer = updated(view, raw(&now));
    OVER.with_borrow_mut(|o| if let Some(o) = o { o.shown = now });
    answer
}

unsafe extern "C-unwind" fn on_exited(view: This, _: Sel, info: This) {
    // The system says it without a drag when the drag ended elsewhere.
    match OVER.take() {
        Some(o) => exited(view, raw(&o.shown)),
        None => exited(view, info),
    }
}

unsafe extern "C-unwind" fn on_prepare(view: This, _: Sel, info: This) -> Bool {
    match shown(info) {
        Some(_) => Bool::YES,
        None => Bool::new(prepare(view, info)),
    }
}

unsafe extern "C-unwind" fn on_perform(view: This, _: Sel, info: This) -> Bool {
    let Some(stand_in) = shown(info) else { return Bool::new(perform(view, info)) };
    OVER.set(None);
    exited(view, raw(&stand_in));
    match receive(&promises(info)) {
        Ok(coming) => {
            if let Some(view) = Retained::retain(view) {
                wait(view, stand_in, coming, Instant::now());
            }
            Bool::YES
        }
        Err(e) => {
            crate::log::line("chromium", format!("couldn't take a file that another app promised: {e}"));
            Bool::NO
        }
    }
}

/// The files of one drop: how many are to come, and those that the other app has written or given up on.
#[derive(Default)]
struct Coming {
    due: usize,
    heard: usize,
    files: Vec<(usize, PathBuf)>,
}

/// Asks the other app to write its files now.
unsafe fn receive(promises: &[Retained<AnyObject>]) -> std::io::Result<Arc<Mutex<Coming>>> {
    let coming = Arc::new(Mutex::new(Coming::default()));
    let queue: Retained<AnyObject> = msg_send![class!(NSOperationQueue), new];
    let dir = folder()?;
    let nothing: Retained<AnyObject> = msg_send![class!(NSDictionary), dictionary];
    for (i, p) in promises.iter().enumerate() {
        // Each its own folder: two can have one name.
        let dir = dir.join((i + 1).to_string());
        std::fs::create_dir(&dir)?;
        let to: Retained<AnyObject> = msg_send![class!(NSURL), fileURLWithPath: &*NSString::from_str(&dir.to_string_lossy()), isDirectory: true];
        let c = coming.clone();
        let written = block2::RcBlock::new(move |url: This, error: This| {
            let path: Option<Retained<NSString>> = if url.is_null() || !error.is_null() { None } else { msg_send![url, path] };
            if !error.is_null() {
                let why: Option<Retained<NSString>> = msg_send![error, localizedDescription];
                crate::log::line("chromium", format!("another app didn't hand over a file that it promised: {}", why.map(|w| w.to_string()).unwrap_or_default()));
            }
            let mut c = c.lock().unwrap_or_else(|e| e.into_inner());
            c.heard += 1;
            if let Some(path) = path {
                c.files.push((i, PathBuf::from(path.to_string())));
            }
        });
        let _: () = msg_send![&**p, receivePromisedFilesAtDestination: &*to, options: &*nothing, operationQueue: &*queue, reader: &*written];
        // One promise can be for several files; their names are known from here on.
        let names: This = msg_send![&**p, fileNames];
        let count: usize = if names.is_null() { 0 } else { msg_send![names, count] };
        coming.lock().unwrap_or_else(|e| e.into_inner()).due += count.max(1);
    }
    Ok(coming)
}

fn wait(view: Retained<AnyObject>, last: Retained<Drag>, coming: Arc<Mutex<Coming>>, since: Instant) {
    crate::platform::later(50, move || {
        let files = {
            let mut c = coming.lock().unwrap_or_else(|e| e.into_inner());
            if c.heard < c.due && since.elapsed() < PATIENCE {
                drop(c);
                return wait(view, last, coming, since);
            }
            c.files.sort();
            c.files.drain(..).map(|(_, f)| f).collect::<Vec<_>>()
        };
        let window: This = unsafe { msg_send![&*view, window] };
        if files.is_empty() || window.is_null() {
            return;
        }
        let drag = unsafe { with_files(raw(&last), &files) };
        unsafe { entered(Retained::as_ptr(&view) as This, raw(&drag)) };
        drop_when_wanted(view, drag, 0);
    });
}

/// The page answers a drag over it a moment later, so the drop waits for its yes.
fn drop_when_wanted(view: Retained<AnyObject>, drag: Retained<Drag>, tries: u32) {
    crate::platform::later(50, move || unsafe {
        let v = Retained::as_ptr(&view) as This;
        let window: This = msg_send![v, window];
        if window.is_null() {
            return;
        }
        let wanted = updated(v, raw(&drag)) != 0;
        if !wanted || tries < 2 {
            if tries < 40 {
                return drop_when_wanted(view, drag, tries + 1);
            }
            crate::log::line("chromium", "the page didn't want the files that were dropped on it");
            return exited(v, raw(&drag));
        }
        if prepare(v, raw(&drag)) {
            perform(v, raw(&drag));
        } else {
            exited(v, raw(&drag));
        }
    });
}

/// Chrome names the types that its page takes: promised files as well.
unsafe extern "C-unwind" fn on_register(view: This, cmd: Sel, types: This) {
    let all: Retained<AnyObject> = msg_send![class!(NSMutableArray), array];
    if !types.is_null() {
        TYPES.with_borrow_mut(|t| *t = Retained::retain(types));
        let _: () = msg_send![&*all, addObjectsFromArray: types];
    }
    let promised: This = msg_send![class!(NSFilePromiseReceiver), readableDraggedTypes];
    if !promised.is_null() {
        let _: () = msg_send![&*all, addObjectsFromArray: promised];
    }
    if let Some(m) = class!(NSView).instance_method(cmd) {
        std::mem::transmute::<Imp, Tells>(m.implementation())(view, cmd, Retained::as_ptr(&all) as This);
    }
}

/// From now on, Chrome's pages take promised files. Once, when Chromium starts and before its first page.
pub fn watch() {
    std::thread::spawn(|| clear_old(&all_folders()));
    let Some(cls) = AnyClass::get(c"WebContentsViewCocoa") else {
        return crate::log::line("chromium", "couldn't find Chrome's page view: files that another app promises can't be dropped");
    };
    let own = |s: Sel| cls.instance_method(s).map(|m| m.implementation());
    let (Some(entered), Some(updated), Some(exited), Some(prepare), Some(perform)) =
        (own(sel!(draggingEntered:)), own(sel!(draggingUpdated:)), own(sel!(draggingExited:)), own(sel!(prepareForDragOperation:)), own(sel!(performDragOperation:)))
    else {
        return crate::log::line("chromium", "Chrome's page view takes drops in another way: files that another app promises can't be dropped");
    };
    if OWN.with(|o| o.set(Own { entered, updated, exited, prepare, perform })).is_err() {
        return;
    }
    let cls = cls as *const AnyClass as *mut AnyClass;
    let put = |name: Sel, new: *const (), types: &std::ffi::CStr| unsafe {
        objc2::ffi::class_replaceMethod(cls, name, std::mem::transmute::<*const (), Imp>(new), types.as_ptr());
    };
    put(sel!(draggingEntered:), on_entered as *const (), c"Q@:@");
    put(sel!(draggingUpdated:), on_updated as *const (), c"Q@:@");
    put(sel!(draggingExited:), on_exited as *const (), c"v@:@");
    put(sel!(prepareForDragOperation:), on_prepare as *const (), c"B@:@");
    put(sel!(performDragOperation:), on_perform as *const (), c"B@:@");
    put(sel!(registerForDraggedTypes:), on_register as *const (), c"v@:@");
}

#[cfg(test)]
mod tests {
    #[test]
    fn only_files_of_valeries_that_quit_are_cleared() {
        let all = std::env::temp_dir().join(format!("valerie-drops-test-{}", crate::mcp::random_hex()));
        // 1 is the system's first program, which always runs; no process has a number this high.
        for d in ["1", "99999999", "notes"] {
            std::fs::create_dir_all(all.join(d)).unwrap();
        }
        super::clear_old(&all);
        let left = |d: &str| all.join(d).exists();
        let got = [left("1"), left("99999999"), left("notes")];
        std::fs::remove_dir_all(&all).unwrap();
        assert_eq!(got, [true, false, true]);
    }
}
