//! Native messaging: an extension from the Chrome Web Store talks to the desktop app it belongs to (1Password, KeePassXC,
//! iCloud Passwords …) through the small program that app registered for Chrome. The app decides which extensions may:
//! its registration lists their ids, and nothing else is ever started. (extensions.native_apps)
use serde_json::Value;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::mpsc;

/// Largest message a program may send, as in Chrome.
const LARGEST: usize = 1024 * 1024;

/// Where apps on a Mac register themselves, for the browsers whose extension ids are the Chrome Web Store's.
fn folders() -> Vec<PathBuf> {
    const BROWSERS: &[&str] = &["Google/Chrome", "Chromium", "BraveSoftware/Brave-Browser", "Microsoft Edge", "Arc/User Data", "Vivaldi"];
    let mine = dirs::home_dir().unwrap_or_default().join("Library/Application Support");
    let mut out: Vec<PathBuf> = BROWSERS.iter().map(|b| mine.join(b).join("NativeMessagingHosts")).collect();
    out.extend(["/Library/Google/Chrome/NativeMessagingHosts", "/Library/Application Support/Chromium/NativeMessagingHosts"].map(PathBuf::from));
    out
}

/// Chromium starts these programs itself, by the same rules, but only looks in a folder next to its profiles.
pub fn for_chromium(data: &Path, on: bool) {
    let all = if on { folders() } else { vec![] };
    if let Err(e) = link(&data.join("NativeMessagingHosts"), &all) {
        crate::log::line("extensions", format!("extensions in Chromium can't reach desktop apps: {e}"));
    }
}

fn link(into: &Path, from: &[PathBuf]) -> std::io::Result<()> {
    if into.exists() {
        std::fs::remove_dir_all(into)?;
    }
    std::fs::create_dir_all(into)?;
    for f in from.iter().flat_map(|d| std::fs::read_dir(d).into_iter().flatten().flatten()).map(|e| e.path()) {
        let Some(name) = f.file_name().filter(|_| f.extension().is_some_and(|x| x == "json")) else { continue };
        let at = into.join(name);
        #[cfg(unix)]
        if at.symlink_metadata().is_err() {
            std::os::unix::fs::symlink(&f, at)?; // the first folder that has it wins
        }
    }
    Ok(())
}

/// The program registered as `app` for the extension `id`, or why there is none.
fn program(app: &str, id: &str, folders: &[PathBuf]) -> Result<PathBuf, String> {
    // Chrome's own rule for these names, which also keeps them from leaving the folder.
    let fine = !app.is_empty() && app.split('.').all(|p| !p.is_empty() && p.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '_'));
    if !fine {
        return Err(format!("\"{app}\" isn't the name of an app"));
    }
    let mut refused = false;
    for folder in folders {
        let Ok(text) = std::fs::read(folder.join(format!("{app}.json"))) else { continue };
        let Ok(m) = serde_json::from_slice::<Value>(&text) else { continue };
        let path = Path::new(m["path"].as_str().unwrap_or(""));
        if m["name"] != app || m["type"] != "stdio" || !path.is_absolute() || !path.is_file() {
            continue;
        }
        let origin = format!("chrome-extension://{id}/");
        if m["allowed_origins"].as_array().is_some_and(|a| a.iter().any(|o| *o == *origin)) {
            return Ok(path.to_path_buf());
        }
        refused = true;
    }
    Err(if refused { format!("{app} doesn't allow this extension") } else { "Specified native messaging host not found.".into() })
}

fn write_message(out: &mut impl Write, message: &[u8]) -> std::io::Result<()> {
    out.write_all(&(message.len() as u32).to_ne_bytes())?;
    out.write_all(message)?;
    out.flush()
}

/// The next message, or None when the program closed its side or sent something that isn't one.
fn read_message(from: &mut impl Read) -> Option<Vec<u8>> {
    let mut size = [0u8; 4];
    from.read_exact(&mut size).ok()?;
    let size = u32::from_ne_bytes(size) as usize;
    if size > LARGEST {
        return None;
    }
    let mut message = vec![0u8; size];
    from.read_exact(&mut message).ok()?;
    serde_json::from_slice::<serde::de::IgnoredAny>(&message).ok()?;
    Some(message)
}

/// A running program. Dropping it closes its input, which tells it to stop.
pub struct Host {
    to: mpsc::Sender<Vec<u8>>,
}

impl Host {
    pub fn send(&self, message: Vec<u8>) {
        let _ = self.to.send(message);
    }
}

/// Start the app's program for the extension with this store id. `heard` gets each message, then None when it's over;
/// it's called on another thread.
pub fn start(app: &str, id: &str, heard: impl Fn(Option<Vec<u8>>) + Send + 'static) -> Result<Host, String> {
    start_in(app, id, &folders(), heard)
}

fn start_in(app: &str, id: &str, folders: &[PathBuf], heard: impl Fn(Option<Vec<u8>>) + Send + 'static) -> Result<Host, String> {
    let program = program(app, id, folders)?;
    let mut command = Command::new(&program);
    command.arg(format!("chrome-extension://{id}/")).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null());
    if let Some(folder) = program.parent() {
        command.current_dir(folder);
    }
    for (name, _) in std::env::vars_os().filter(|(n, _)| n.to_string_lossy().starts_with("VALERIE_")) {
        command.env_remove(name);
    }
    let mut child = command.spawn().map_err(|e| format!("couldn't start {}: {e}", program.display()))?;
    let (mut stdin, mut stdout) = (child.stdin.take().ok_or("no input")?, child.stdout.take().ok_or("no output")?);
    let (to, messages) = mpsc::channel::<Vec<u8>>();
    // Writing waits when the program is slow to read, so it has a thread of its own.
    std::thread::spawn(move || {
        while let Ok(m) = messages.recv() {
            if write_message(&mut stdin, &m).is_err() {
                break;
            }
        }
        drop(stdin);
        stop(child);
    });
    std::thread::spawn(move || {
        while let Some(m) = read_message(&mut stdout) {
            heard(Some(m));
        }
        heard(None);
    });
    Ok(Host { to })
}

/// Its input is closed: give it two seconds to leave by itself, as Chrome does.
fn stop(mut child: Child) {
    for _ in 0..40 {
        if !matches!(child.try_wait(), Ok(None)) {
            return;
        }
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
    let _ = child.kill();
    let _ = child.wait();
}

#[cfg(target_os = "macos")]
pub use mac::{connect, error, send_once};

#[cfg(target_os = "macos")]
mod mac {
    use super::Host;
    use objc2::rc::Retained;
    use objc2::runtime::AnyObject;
    use objc2::{class, msg_send};
    use objc2_foundation::NSString;
    use std::cell::{Cell, RefCell};
    use std::collections::HashMap;

    type Reply = block2::RcBlock<dyn Fn(*mut AnyObject, *mut AnyObject)>;

    /// An open connection: WebKit's end of it (letting go of it disconnects it) and the program's.
    struct Line {
        port: Retained<AnyObject>,
        host: Host,
    }

    thread_local! {
        static LINES: RefCell<HashMap<u64, Line>> = RefCell::new(HashMap::new());
        /// One-time messages waiting for their one answer.
        static ONCE: RefCell<HashMap<u64, (Reply, Host)>> = RefCell::new(HashMap::new());
        static NEXT: Cell<u64> = const { Cell::new(1) };
    }

    fn next() -> u64 {
        NEXT.set(NEXT.get() + 1);
        NEXT.get()
    }

    /// Run `work` on the main thread, in order.
    fn on_main(work: impl FnOnce() + Send + 'static) {
        extern "C" {
            static _dispatch_main_q: std::ffi::c_void;
            fn dispatch_async_f(queue: *const std::ffi::c_void, context: *mut std::ffi::c_void, work: extern "C" fn(*mut std::ffi::c_void));
        }
        extern "C" fn run(work: *mut std::ffi::c_void) {
            let work = *unsafe { Box::from_raw(work as *mut Box<dyn FnOnce() + Send>) };
            work();
        }
        let work: Box<Box<dyn FnOnce() + Send>> = Box::new(Box::new(work));
        unsafe { dispatch_async_f(&raw const _dispatch_main_q, Box::into_raw(work) as *mut std::ffi::c_void, run) };
    }

    pub fn error(text: &str) -> Retained<AnyObject> {
        let (text, key, domain) = (NSString::from_str(text), NSString::from_str("NSLocalizedDescription"), NSString::from_str("Valerie"));
        unsafe {
            let info: *mut AnyObject = msg_send![class!(NSDictionary), dictionaryWithObject: &*text, forKey: &*key];
            let e: *mut AnyObject = msg_send![class!(NSError), errorWithDomain: &*domain, code: 1isize, userInfo: info];
            Retained::retain(e).expect("NSError")
        }
    }

    /// A message from WebKit as JSON (4: a bare string or number counts too).
    fn to_json(message: *mut AnyObject) -> Option<Vec<u8>> {
        if message.is_null() {
            return Some(b"null".to_vec());
        }
        unsafe {
            let no_error: *mut *mut AnyObject = std::ptr::null_mut();
            let data: *mut AnyObject = msg_send![class!(NSJSONSerialization), dataWithJSONObject: message, options: 4usize, error: no_error];
            if data.is_null() {
                return None;
            }
            let n: usize = msg_send![data, length];
            let bytes: *const std::ffi::c_void = msg_send![data, bytes];
            Some(if n == 0 { vec![] } else { std::slice::from_raw_parts(bytes.cast::<u8>(), n).to_vec() })
        }
    }

    fn from_json(json: &[u8]) -> Option<Retained<AnyObject>> {
        unsafe {
            let no_error: *mut *mut AnyObject = std::ptr::null_mut();
            let data: *mut AnyObject = msg_send![class!(NSData), dataWithBytes: json.as_ptr().cast::<std::ffi::c_void>(), length: json.len()];
            let object: *mut AnyObject = msg_send![class!(NSJSONSerialization), JSONObjectWithData: data, options: 4usize, error: no_error];
            Retained::retain(object)
        }
    }

    /// runtime.connectNative: `port` is WebKit's end. An error is why it can't be connected.
    pub fn connect(name: &str, id: &str, port: *mut AnyObject) -> Result<(), Retained<AnyObject>> {
        let app = unsafe {
            let s: *mut NSString = msg_send![port, applicationIdentifier];
            s.as_ref().map(|s| s.to_string()).unwrap_or_default()
        };
        let Some(port) = (unsafe { Retained::retain(port) }) else { return Err(error("no port")) };
        let line = next();
        let heard = move |m: Option<Vec<u8>>| on_main(move || said(line, m));
        let host = super::start(&app, id, heard).map_err(|why| {
            crate::log::line("extensions", format!("{name} can't reach {app}: {why}"));
            error(&why)
        })?;
        crate::log::line("extensions", format!("{name} is talking to {app}"));
        let from_page = block2::RcBlock::new(move |message: *mut AnyObject, _error: *mut AnyObject| {
            if let Some(json) = to_json(message) {
                LINES.with_borrow(|l| l.get(&line).map(|l| l.host.send(json)));
            }
        });
        let gone = block2::RcBlock::new(move |_error: *mut AnyObject| {
            // Later: WebKit is still using the port while it says this.
            on_main(move || drop(LINES.with_borrow_mut(|l| l.remove(&line))));
        });
        unsafe {
            let _: () = msg_send![&*port, setMessageHandler: &*from_page];
            let _: () = msg_send![&*port, setDisconnectHandler: &*gone];
        }
        LINES.with_borrow_mut(|l| l.insert(line, Line { port, host }));
        Ok(())
    }

    /// The program on `line` said something, or (None) stopped.
    fn said(line: u64, message: Option<Vec<u8>>) {
        match message {
            Some(m) => {
                let port = LINES.with_borrow(|l| l.get(&line).map(|l| l.port.clone()));
                if let (Some(port), Some(m)) = (port, from_json(&m)) {
                    let done: *const block2::Block<dyn Fn(*mut AnyObject)> = std::ptr::null();
                    let _: () = unsafe { msg_send![&*port, sendMessage: &*m, completionHandler: done] };
                }
            }
            None => {
                if let Some(l) = LINES.with_borrow_mut(|l| l.remove(&line)) {
                    let _: () = unsafe { msg_send![&*l.port, disconnect] };
                }
            }
        }
    }

    /// runtime.sendNativeMessage: one message, one answer, then the program stops.
    pub fn send_once(name: &str, id: &str, app: &str, message: *mut AnyObject, reply: Reply) {
        let fail = |why: &str| {
            crate::log::line("extensions", format!("{name} can't reach {app}: {why}"));
            reply.call((std::ptr::null_mut(), Retained::as_ptr(&error(why)) as *mut AnyObject));
        };
        let Some(json) = to_json(message) else { return fail("the message isn't JSON") };
        let once = next();
        match super::start(app, id, move |m| on_main(move || answered(once, m))) {
            Ok(host) => {
                host.send(json);
                ONCE.with_borrow_mut(|o| o.insert(once, (reply.clone(), host)));
            }
            Err(why) => fail(&why),
        }
    }

    fn answered(once: u64, message: Option<Vec<u8>>) {
        let Some((reply, _host)) = ONCE.with_borrow_mut(|o| o.remove(&once)) else { return };
        match message.as_deref().and_then(from_json) {
            Some(m) => reply.call((Retained::as_ptr(&m) as *mut AnyObject, std::ptr::null_mut())),
            None => reply.call((std::ptr::null_mut(), Retained::as_ptr(&error("Native host has exited.")) as *mut AnyObject)),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    const ID: &str = "aeblfdkhhhdcdjpifhhbdiojplfjncoa";

    /// A folder with one app registered, whose program is `script`.
    fn registered(test: &str, script: &str) -> PathBuf {
        use std::os::unix::fs::PermissionsExt;
        let dir = std::env::temp_dir().join(format!("valerie-native-{test}-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let program = dir.join("host.sh");
        std::fs::write(&program, script).unwrap();
        std::fs::set_permissions(&program, std::fs::Permissions::from_mode(0o755)).unwrap();
        let m = serde_json::json!({ "name": "com.example.vault", "type": "stdio", "path": program, "allowed_origins": [format!("chrome-extension://{ID}/")] });
        std::fs::write(dir.join("com.example.vault.json"), m.to_string()).unwrap();
        dir
    }

    #[test]
    fn only_the_extensions_an_app_names_reach_it() {
        let dir = registered("names", "#!/bin/sh\n");
        let at = [dir.clone()];
        assert_eq!(program("com.example.vault", ID, &at), Ok(dir.join("host.sh")));
        assert!(program("com.example.vault", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", &at).unwrap_err().contains("doesn't allow"));
        assert!(program("com.example.other", ID, &at).unwrap_err().contains("not found"));
        for bad in ["", "../com.example.vault", "com..vault", "/etc/passwd", "Com.Example"] {
            assert!(program(bad, ID, &at).unwrap_err().contains("isn't the name"), "{bad}");
        }
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn chromium_finds_what_apps_registered() {
        let (dir, second) = (registered("links", "#!/bin/sh\n"), registered("links2", "#!/bin/sh\n"));
        std::fs::write(second.join("com.example.more.json"), "{}").unwrap();
        let into = dir.join("chromium/NativeMessagingHosts");
        for _ in 0..2 {
            link(&into, &[dir.clone(), second.clone(), dir.join("missing")]).unwrap();
            assert_eq!(std::fs::read_link(into.join("com.example.vault.json")).unwrap(), dir.join("com.example.vault.json"));
            assert!(into.join("com.example.more.json").is_file());
            assert_eq!(std::fs::read_dir(&into).unwrap().count(), 2, "only registrations");
        }
        link(&into, &[]).unwrap();
        assert!(!into.join("com.example.vault.json").exists() && dir.join("com.example.vault.json").exists());
        std::fs::remove_dir_all(dir).unwrap();
        std::fs::remove_dir_all(second).unwrap();
    }

    #[test]
    fn messages_go_there_and_back_until_it_stops() {
        // cat hands every message back exactly as it came, and leaves when its input closes.
        let dir = registered("echo", "#!/bin/sh\nexec cat\n");
        let (tx, rx) = mpsc::channel();
        let host = start_in("com.example.vault", ID, &[dir.clone()], move |m| tx.send(m).unwrap()).unwrap();
        for m in [&br#"{"unlock":true}"#[..], "\"ключ\"".as_bytes()] {
            host.send(m.to_vec());
            assert_eq!(rx.recv_timeout(Duration::from_secs(20)).unwrap().unwrap(), m);
        }
        drop(host);
        assert_eq!(rx.recv_timeout(Duration::from_secs(20)).unwrap(), None);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_program_that_talks_nonsense_is_cut_off() {
        assert_eq!(read_message(&mut &b"Hello, I am not a host"[..]), None, "a huge length");
        assert_eq!(read_message(&mut &[4u8, 0, 0, 0, b'o', b'o', b'p', b's'][..]), None, "not JSON");
        assert_eq!(read_message(&mut &[2u8, 0, 0, 0, b'{'][..]), None, "cut short");
        assert_eq!(read_message(&mut &[2u8, 0, 0, 0, b'{', b'}'][..]).unwrap(), b"{}");
    }
}
