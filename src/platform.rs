//! Small OS-specific touches that wry/tao don't expose.
use wry::WebView;

/// Stable per-profile id; on macOS it names an isolated WKWebsiteDataStore.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub fn profile_id(name: &str) -> [u8; 16] {
    let mut out = [0u8; 16];
    for (half, seed) in [(0usize, 0xcbf29ce484222325u64), (8, 0x84222325cbf29ce4)] {
        let mut h = seed;
        for b in name.bytes() {
            h ^= b as u64;
            h = h.wrapping_mul(0x100000001b3);
        }
        out[half..half + 8].copy_from_slice(&h.to_le_bytes());
    }
    out[6] = (out[6] & 0x0f) | 0x40; // RFC 4122 version 4 / variant bits so it is a well-formed UUID
    out[8] = (out[8] & 0x3f) | 0x80;
    out
}

/// A program Valerie starts for itself. On Windows it would otherwise open a console window of its own. On a Mac it's started by its
/// full path: with only a name and a PATH of its own, Rust copies Valerie first (fork), and a copy made while Chromium holds its
/// memory lock hangs for good, along with whoever waits for it and the port that agents use.
pub fn command(program: impl AsRef<std::ffi::OsStr>) -> std::process::Command {
    let program = program.as_ref();
    #[cfg(target_os = "macos")]
    let program = &*full_path(program, &crate::ai::search_path());
    #[cfg_attr(not(windows), allow(unused_mut))]
    let mut c = std::process::Command::new(program);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        c.creation_flags(CREATE_NO_WINDOW);
    }
    c
}

/// Where a program's name leads on `path`. One that isn't there gets a path too, so that starting it says it wasn't found.
#[cfg(target_os = "macos")]
fn full_path(program: &std::ffi::OsStr, path: &str) -> std::path::PathBuf {
    use std::os::unix::fs::PermissionsExt;
    let name = std::path::Path::new(program);
    if name.components().count() != 1 || name.has_root() {
        return name.to_path_buf();
    }
    let runs = |p: &std::path::PathBuf| std::fs::metadata(p).is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0);
    std::env::split_paths(path).filter(|d| d.is_absolute()).map(|d| d.join(name)).find(runs).unwrap_or_else(|| std::path::Path::new("/usr/bin").join(name))
}

/// The names of the shortcuts in this Mac's Shortcuts app, sorted. When it doesn't answer, what it said last.
pub fn shortcut_names() -> Vec<String> {
    static LAST: std::sync::Mutex<Vec<String>> = std::sync::Mutex::new(Vec::new());
    let mut last = LAST.lock().unwrap_or_else(|e| e.into_inner());
    if cfg!(target_os = "macos") {
        match ask_for_shortcuts() {
            Ok(names) => *last = names,
            Err(e) => crate::log::line("sync", &format!("couldn't list this Mac's shortcuts: {e:#}")),
        }
    }
    last.clone()
}

fn ask_for_shortcuts() -> anyhow::Result<Vec<String>> {
    use std::io::Read;
    use std::process::Stdio;
    let mut c = command("/usr/bin/shortcuts").arg("list").stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn()?;
    let mut out = c.stdout.take().unwrap();
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let mut text = Vec::new();
        let _ = tx.send(out.read_to_end(&mut text).map(|_| text));
    });
    // Sync waits for this, so it can't take long.
    let text = rx.recv_timeout(std::time::Duration::from_secs(5));
    if text.is_err() {
        let _ = c.kill();
    }
    let ended = c.wait()?;
    let text = text.map_err(|_| anyhow::anyhow!("no answer after 5 seconds"))??;
    anyhow::ensure!(ended.success(), "it ended with {ended}");
    Ok(sorted_names(&String::from_utf8_lossy(&text)))
}

/// One name a line. The Shortcuts app's own order changes, and each change would be a sync.
fn sorted_names(text: &str) -> Vec<String> {
    let mut names: Vec<String> = text.lines().map(str::trim).filter(|l| !l.is_empty()).map(String::from).collect();
    names.sort();
    names.dedup();
    names
}

/// Tell the user Valerie can't start: a Windows app started from the Start menu has no terminal to print to.
#[cfg(windows)]
pub fn startup_error(text: &str) {
    use windows::{core::{w, HSTRING}, Win32::UI::WindowsAndMessaging::{MessageBoxW, MB_ICONERROR}};
    unsafe { MessageBoxW(None, &HSTRING::from(text), w!("Valerie"), MB_ICONERROR) };
}

/// Questions of pages (and of Valerie) that wait for an answer: an alert, "Leave site?". Its page stands still until then.
static QUESTIONS_OPEN: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

pub fn question_open() -> bool {
    QUESTIONS_OPEN.load(std::sync::atomic::Ordering::Relaxed) > 0
}

/// Whether Valerie is the app in front. Only a Mac says so here.
pub fn is_in_front() -> bool {
    #[cfg(target_os = "macos")]
    unsafe {
        let app: *mut objc2::runtime::AnyObject = objc2::msg_send![objc2::class!(NSApplication), sharedApplication];
        objc2::msg_send![app, isActive]
    }
    #[cfg(not(target_os = "macos"))]
    true
}

/// Open a URL or file with the OS default handler.
pub fn open_external(target: &str) {
    #[cfg(target_os = "macos")]
    let r = crate::platform::command("open").arg(target).spawn();
    #[cfg(target_os = "windows")]
    let r = crate::platform::command("cmd").args(["/C", "start", "", target]).spawn();
    #[cfg(all(unix, not(target_os = "macos")))]
    let r = crate::platform::command("xdg-open").arg(target).spawn();
    if let Err(e) = r {
        crate::log::line("open", format!("could not open {target}: {e}"));
    }
}

/// Show a file in its folder (Finder, Explorer), selected where the system can.
pub fn reveal(path: &str) {
    #[cfg(target_os = "macos")]
    let r = crate::platform::command("open").args(["-R", path]).spawn();
    #[cfg(target_os = "windows")]
    let r = crate::platform::command("explorer").arg(format!("/select,{path}")).spawn();
    #[cfg(all(unix, not(target_os = "macos")))]
    let r = crate::platform::command("xdg-open").arg(std::path::Path::new(path).parent().unwrap_or(std::path::Path::new("/"))).spawn();
    if let Err(e) = r {
        crate::log::line("open", format!("could not show {path}: {e}"));
    }
}

/// Terminal apps a terminal editor can open in (the `terminal` setting).
pub const TERMINALS: &[&str] = &["Terminal", "iTerm", "Ghostty", "WezTerm", "kitty", "Alacritty"];
const TERMINAL_EDITORS: &[&str] = &["vim", "vi", "nvim", "nano", "emacs", "hx", "helix", "micro", "kak", "pico", "ed"];

/// `editor` as the command to run in a terminal, if it's a terminal editor.
fn terminal_command(editor: &str) -> Option<&str> {
    let e = editor.trim();
    if let Some(cmd) = e.strip_prefix("terminal:") {
        return Some(cmd.trim());
    }
    TERMINAL_EDITORS.contains(&e.split_whitespace().next().unwrap_or("")).then_some(e)
}

/// Whether a program can be started by name here.
fn on_path(program: &str) -> bool {
    std::env::split_paths(&crate::ai::search_path()).any(|dir| {
        ["", ".exe", ".cmd", ".bat"].iter().any(|ext| dir.join(format!("{program}{ext}")).is_file())
    })
}

#[cfg(target_os = "windows")]
fn exit_ok() -> std::process::ExitStatus {
    use std::os::windows::process::ExitStatusExt;
    std::process::ExitStatus::from_raw(0)
}

pub fn shell_quote(s: &str) -> String {
    format!("'{}'", s.replace('\'', "'\\''"))
}

/// Open a text file the way the `editor` setting says: the default app, an app by name, or a terminal editor
/// running in the `terminal` app.
pub fn open_in_editor(path: &std::path::Path, editor: &str, terminal: &str) -> Result<(), String> {
    let file = path.to_string_lossy().to_string();
    let ran = |r: std::io::Result<std::process::ExitStatus>| match r {
        Ok(s) if s.success() => Ok(()),
        Ok(_) => Err("it isn't installed".to_string()),
        Err(e) => Err(e.to_string()),
    };
    if let Some(cmd) = terminal_command(editor) {
        // Settings sync, and the editor picked on one computer may not be on this one.
        let program = cmd.split_whitespace().next().unwrap_or(cmd);
        if !on_path(program) {
            crate::log::line("editor", format!("{program} isn't on this computer, so the file opens in the usual app"));
            #[cfg(target_os = "windows")]
            return ran(crate::platform::command("notepad").arg(path).spawn().map(|_| exit_ok()));
            #[cfg(not(target_os = "windows"))]
            return open_in_editor(path, "default", terminal);
        }
        #[cfg(not(target_os = "windows"))]
        let line = format!("{cmd} {}", shell_quote(&file));
        #[cfg(target_os = "windows")]
        let line = format!("{cmd} \"{file}\"");
        #[cfg(target_os = "macos")]
        {
            let shell = std::env::var("SHELL").unwrap_or_else(|_| "/bin/zsh".into());
            let osa = |script: String| ran(crate::platform::command("osascript").args(["-e", &script]).status());
            let esc = |s: &str| s.replace('\\', "\\\\").replace('"', "\\\"");
            return match terminal.to_lowercase().as_str() {
                "iterm" | "iterm2" => osa(format!(
                    "tell application \"iTerm\"\nactivate\ncreate window with default profile command \"{}\"\nend tell",
                    esc(&format!("{shell} -lc {}", shell_quote(&line)))
                )),
                "ghostty" => ran(crate::platform::command("open").args(["-na", "Ghostty", "--args", "-e", &shell, "-lc", &line]).status()),
                "wezterm" => ran(crate::platform::command("open").args(["-na", "WezTerm", "--args", "start", "--", &shell, "-lc", &line]).status()),
                "kitty" => ran(crate::platform::command("open").args(["-na", "kitty", "--args", &shell, "-lc", &line]).status()),
                "alacritty" => ran(crate::platform::command("open").args(["-na", "Alacritty", "--args", "-e", &shell, "-lc", &line]).status()),
                _ => osa(format!("tell application \"Terminal\"\nactivate\ndo script \"{}\"\nend tell", esc(&line))),
            };
        }
        #[cfg(target_os = "windows")]
        return ran(crate::platform::command("cmd").args(["/C", "start", "", "cmd", "/K", &line]).status());
        #[cfg(all(unix, not(target_os = "macos")))]
        return ran(crate::platform::command("x-terminal-emulator").args(["-e", "sh", "-c", &line]).status());
    }
    let _ = terminal;
    match editor.trim().to_lowercase().as_str() {
        "default" | "" => {
            #[cfg(target_os = "macos")]
            {
                // No app set for .yaml files: fall back to the plain text editor.
                if !crate::platform::command("open").arg(path).status().is_ok_and(|s| s.success()) {
                    return ran(crate::platform::command("open").arg("-t").arg(path).status());
                }
                Ok(())
            }
            #[cfg(not(target_os = "macos"))]
            {
                open_external(&file);
                Ok(())
            }
        }
        "textedit" if cfg!(target_os = "macos") => ran(crate::platform::command("open").args(["-a", "TextEdit"]).arg(path).status()),
        _ => {
            #[cfg(target_os = "macos")]
            return ran(crate::platform::command("open").args(["-a", editor.trim()]).arg(path).status());
            #[cfg(not(target_os = "macos"))]
            {
                let mut words = editor.split_whitespace();
                let prog = words.next().unwrap_or_default();
                crate::platform::command(prog).args(words).arg(path).spawn().map(|_| ()).map_err(|e| e.to_string())
            }
        }
    }
}

#[cfg(target_os = "macos")]
mod mac {
    use objc2::rc::Retained;
    use objc2::runtime::{AnyObject, NSObject, NSObjectProtocol};
    use objc2::{define_class, msg_send, DefinedClass, MainThreadMarker, MainThreadOnly};
    use objc2_foundation::NSString;
    use wry::{WebView, WebViewExtMacOS};

    /// A page's WKWebView: a tab's (wry's WebView) or a pop-up window's.
    pub trait PageView {
        fn raw(&self) -> *mut AnyObject;
    }

    impl PageView for WebView {
        fn raw(&self) -> *mut AnyObject {
            let v = self.webview();
            objc2::rc::Retained::as_ptr(&v) as *mut AnyObject
        }
    }

    fn ptr(wv: &impl PageView) -> *mut AnyObject {
        wv.raw()
    }

    thread_local! {
        /// Pop-up windows by the id agents use for them. Weak: the window owns its page, and closing it frees both.
        static POPUPS: std::cell::RefCell<Vec<(u64, objc2::rc::Weak<AnyObject>)>> = const { std::cell::RefCell::new(Vec::new()) };
        /// The web processes of closed pages, and when each closed.
        static CLOSED_PAGES: std::cell::RefCell<Vec<(u32, std::time::Instant)>> = const { std::cell::RefCell::new(Vec::new()) };
        static ON_CLOSED: std::cell::RefCell<Option<std::rc::Rc<dyn Fn()>>> = const { std::cell::RefCell::new(None) };
    }

    pub fn next_popup_id() -> u64 {
        static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(super::FIRST_POPUP_ID);
        NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    }

    /// Give a pop-up's page an id, so agents and saved logins can reach it while its window is open.
    pub fn note_popup(webview: &impl objc2::Message) -> u64 {
        let id = next_popup_id();
        let view = unsafe { objc2::rc::Retained::retain(webview as *const _ as *mut AnyObject) };
        if let Some(view) = view {
            POPUPS.with_borrow_mut(|p| {
                p.retain(|(_, v)| v.load().is_some());
                p.push((id, objc2::rc::Weak::from_retained(&view)));
            });
        }
        id
    }

    /// The id of the pop-up whose web view is at `address` (wry's "valerie-view"), if it is one.
    pub fn popup_at(address: usize) -> Option<u64> {
        POPUPS.with_borrow(|p| p.iter().find(|(_, v)| v.load().is_some_and(|v| objc2::rc::Retained::as_ptr(&v) as usize == address)).map(|(id, _)| *id))
    }

    struct PopupRules {
        may: Box<dyn Fn(String, bool) -> bool>,
        /// The navigation delegate of the page that opened the pop-up: files that the pop-up downloads are saved as that page's.
        files: Option<Retained<AnyObject>>,
    }

    define_class!(
        #[unsafe(super(NSObject))]
        #[thread_kind = MainThreadOnly]
        #[name = "ValeriePopupNavigation"]
        #[ivars = PopupRules]
        struct PopupNavigation;

        impl PopupNavigation {
            #[unsafe(method(webView:decidePolicyForNavigationAction:decisionHandler:))]
            fn decide(&self, _view: *mut AnyObject, action: *mut AnyObject, answer: &block2::Block<dyn Fn(isize)>) {
                const CANCEL: isize = 0;
                const ALLOW: isize = 1;
                const DOWNLOAD: isize = 2;
                let (url, main, download) = unsafe {
                    let request: *mut AnyObject = msg_send![action, request];
                    let frame: *mut AnyObject = msg_send![action, targetFrame];
                    let main: bool = !frame.is_null() && msg_send![frame, isMainFrame];
                    let download: bool = msg_send![action, shouldPerformDownload];
                    (address_of(request), main, download)
                };
                answer.call((if download { DOWNLOAD } else if (self.ivars().may)(url, main) { ALLOW } else { CANCEL },));
            }

            #[unsafe(method(webView:decidePolicyForNavigationResponse:decisionHandler:))]
            fn decide_answer(&self, view: *mut AnyObject, response: *mut AnyObject, answer: &block2::Block<dyn Fn(isize)>) {
                match &self.ivars().files {
                    Some(files) => unsafe { msg_send![&**files, webView: view, decidePolicyForNavigationResponse: response, decisionHandler: answer] },
                    None => answer.call((1,)),
                }
            }

            #[unsafe(method(webView:navigationAction:didBecomeDownload:))]
            fn link_became_download(&self, view: *mut AnyObject, action: *mut AnyObject, download: *mut AnyObject) {
                if let Some(files) = &self.ivars().files {
                    let _: () = unsafe { msg_send![&**files, webView: view, navigationAction: action, didBecomeDownload: download] };
                }
                close_if_empty(view);
            }

            #[unsafe(method(webView:navigationResponse:didBecomeDownload:))]
            fn answer_became_download(&self, view: *mut AnyObject, response: *mut AnyObject, download: *mut AnyObject) {
                if let Some(files) = &self.ivars().files {
                    let _: () = unsafe { msg_send![&**files, webView: view, navigationResponse: response, didBecomeDownload: download] };
                }
                close_if_empty(view);
            }
        }

        unsafe impl NSObjectProtocol for PopupNavigation {}
    );

    /// A pop-up that a site opened only for a file has nothing to show.
    fn close_if_empty(view: *mut AnyObject) {
        unsafe {
            let list: *mut AnyObject = msg_send![view, backForwardList];
            let shows: *mut AnyObject = msg_send![list, currentItem];
            let Some(view) = Retained::retain(view).filter(|_| shows.is_null()) else { return };
            let js = NSString::from_str("document.title || document.body && (document.body.firstElementChild || document.body.textContent.trim()) ? 'full' : 'empty'");
            let page = view.clone();
            // The opener can have written something into it.
            let said = block2::RcBlock::new(move |result: *mut AnyObject, _error: *mut AnyObject| {
                let text: bool = !result.is_null() && msg_send![result, isKindOfClass: objc2::class!(NSString)];
                if text && (*(result as *mut NSString)).to_string() == "empty" {
                    let window: *mut AnyObject = msg_send![&*page, window];
                    // Two files at once ask twice, and closing it a second time would free it twice.
                    let open: bool = !window.is_null() && msg_send![window, isVisible];
                    if open {
                        let _: () = msg_send![window, close];
                    }
                }
            });
            let _: () = msg_send![&*view, evaluateJavaScript: &*js, completionHandler: &*said];
        }
    }

    /// `may(address, whole page)` says whether a pop-up window goes somewhere. It lives as long as the pop-up's page.
    pub fn on_popup_navigation(webview: &impl objc2::Message, opener: &impl objc2::Message, may: impl Fn(String, bool) -> bool + 'static) {
        static KEY: u8 = 0;
        let Some(mtm) = MainThreadMarker::new() else { return };
        let view = webview as *const _ as *mut AnyObject;
        unsafe {
            let files: *mut AnyObject = msg_send![opener as *const _ as *mut AnyObject, navigationDelegate];
            let rules = PopupRules { may: Box::new(may), files: Retained::retain(files) };
            let this: Retained<PopupNavigation> = msg_send![super(PopupNavigation::alloc(mtm).set_ivars(rules)), init];
            let _: () = msg_send![view, setNavigationDelegate: &*this];
            // WebKit doesn't keep its delegates.
            objc2::ffi::objc_setAssociatedObject(view, (&raw const KEY).cast(), Retained::as_ptr(&this) as *mut AnyObject, objc2::ffi::OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }

    /// The address that a web view shows, or "".
    pub fn address(webview: &impl objc2::Message) -> String {
        unsafe { address_of(webview as *const _ as *mut AnyObject) }
    }

    /// The URL of a web view or a request.
    unsafe fn address_of(it: *mut AnyObject) -> String {
        let url: *mut AnyObject = msg_send![it, URL];
        if url.is_null() {
            return String::new();
        }
        let text: Option<Retained<NSString>> = msg_send![url, absoluteString];
        text.map(|t| t.to_string()).unwrap_or_default()
    }

    /// An open pop-up window's page. Hold it only for the moment: it keeps the page alive.
    pub enum PopupPage {
        Web(WebPopup),
        /// Chromium keeps the window of a pop-up that a Chromium tab opened; chromium_view.rs reaches it by this id.
        Chromium(u64),
    }

    pub struct WebPopup(objc2::rc::Retained<AnyObject>);

    impl PageView for WebPopup {
        fn raw(&self) -> *mut AnyObject {
            objc2::rc::Retained::as_ptr(&self.0) as *mut AnyObject
        }
    }

    impl PopupPage {
        pub fn web(self) -> Option<WebPopup> {
            match self {
                PopupPage::Web(p) => Some(p),
                PopupPage::Chromium(_) => None,
            }
        }

        pub fn url(&self) -> Option<String> {
            match self {
                PopupPage::Web(p) => p.url(),
                PopupPage::Chromium(id) => crate::chromium_view::popup_page(*id).map(|(url, _)| url),
            }
        }

        pub fn title(&self) -> String {
            match self {
                PopupPage::Web(p) => p.title(),
                PopupPage::Chromium(id) => crate::chromium_view::popup_page(*id).map(|(_, title)| title).unwrap_or_default(),
            }
        }

        pub fn eval(&self, js: &str, done: impl FnOnce(Option<String>) + 'static) {
            match self {
                PopupPage::Web(p) => p.eval(js, done),
                PopupPage::Chromium(id) => crate::chromium_view::popup_eval(*id, js, done),
            }
        }

        pub fn raise(&self) {
            match self {
                PopupPage::Web(p) => p.raise(),
                PopupPage::Chromium(id) => crate::chromium_view::popup_raise(*id),
            }
        }

        pub fn close(&self) {
            match self {
                PopupPage::Web(p) => p.close(),
                PopupPage::Chromium(id) => crate::chromium_view::popup_close(*id),
            }
        }

        pub fn real_click(&self, x: f64, y: f64, right: bool, clicks: isize) -> Result<(), String> {
            match self {
                PopupPage::Web(p) => real_click(p, x, y, right, clicks),
                PopupPage::Chromium(id) => {
                    if clicks > 0 && !right {
                        note_press(std::ptr::null_mut(), objc2_foundation::NSPoint::new(0.0, 0.0));
                    }
                    crate::chromium_view::popup_click(*id, x, y, right, clicks);
                    Ok(())
                }
            }
        }

        /// As `take_press`. Chromium keeps its pop-ups' windows to itself, so there a press in any window counts.
        pub fn take_press(&self) -> bool {
            match self {
                PopupPage::Web(p) => take_press(p),
                PopupPage::Chromium(_) => pressed(None),
            }
        }

        pub fn snapshot(&self, width: f64, done: impl FnOnce(Result<Vec<u8>, String>) + 'static) {
            match self {
                PopupPage::Web(p) => snapshot(p, width, done),
                PopupPage::Chromium(id) => crate::chromium_view::popup_file(*id, "Page.captureScreenshot", serde_json::json!({ "format": "png" }), done),
            }
        }

        pub fn snapshot_full(&self, done: impl FnOnce(Result<Vec<u8>, String>) + 'static) {
            match self {
                PopupPage::Web(p) => snapshot_full(p, done),
                PopupPage::Chromium(id) => crate::chromium_view::popup_file(*id, "Page.captureScreenshot", serde_json::json!({ "format": "png", "captureBeyondViewport": true }), done),
            }
        }

        pub fn page_pdf(&self, done: impl FnOnce(Result<Vec<u8>, String>) + 'static) {
            match self {
                PopupPage::Web(p) => page_pdf(p, done),
                PopupPage::Chromium(id) => crate::chromium_view::popup_file(*id, "Page.printToPDF", serde_json::json!({ "printBackground": true }), done),
            }
        }
    }

    /// The pop-up with this id, while its window is open.
    pub fn popup(id: u64) -> Option<PopupPage> {
        if crate::chromium_view::popup_page(id).is_some() {
            return Some(PopupPage::Chromium(id));
        }
        let view = POPUPS.with_borrow(|p| p.iter().find(|(n, _)| *n == id).and_then(|(_, v)| v.load()))?;
        let page = WebPopup(view);
        (!page.window().is_null()).then_some(PopupPage::Web(page))
    }

    impl WebPopup {
        fn window(&self) -> *mut AnyObject {
            unsafe { msg_send![self.raw(), window] }
        }

        pub fn url(&self) -> Option<String> {
            unsafe {
                let url: *mut AnyObject = msg_send![self.raw(), URL];
                if url.is_null() {
                    return None;
                }
                let text: *mut objc2_foundation::NSString = msg_send![url, absoluteString];
                (!text.is_null()).then(|| (*text).to_string())
            }
        }

        pub fn title(&self) -> String {
            unsafe {
                let title: *mut objc2_foundation::NSString = msg_send![self.raw(), title];
                if title.is_null() { String::new() } else { wry::text(&*title) }
            }
        }

        /// Run a script that returns a string. `done` gets "" when the script threw, and None when the page left first.
        pub fn eval(&self, js: &str, done: impl FnOnce(Option<String>) + 'static) {
            let done = std::cell::RefCell::new(Some(done));
            let block = block2::RcBlock::new(move |value: *mut AnyObject, error: *mut AnyObject| {
                let Some(done) = done.borrow_mut().take() else { return };
                unsafe {
                    if !error.is_null() {
                        let code: isize = msg_send![error, code];
                        return done((code == 4).then(String::new)); // WKErrorJavaScriptExceptionOccurred
                    }
                    let is_text = !value.is_null() && msg_send![value, isKindOfClass: objc2::class!(NSString)];
                    done(Some(if is_text { wry::text(&*(value as *mut objc2_foundation::NSString)) } else { String::new() }))
                }
            });
            let js = objc2_foundation::NSString::from_str(js);
            unsafe {
                let _: () = msg_send![self.raw(), evaluateJavaScript: &*js, completionHandler: &*block];
            }
        }

        pub fn raise(&self) {
            let _: () = unsafe { msg_send![self.window(), makeKeyAndOrderFront: std::ptr::null_mut::<AnyObject>()] };
        }

        pub fn close(&self) {
            let _: () = unsafe { msg_send![self.window(), close] };
        }
    }

    /// Whether the page is using the camera and the microphone (WKMediaCaptureState: 0 none, 1 active, 2 muted).
    pub fn capturing(wv: &WebView) -> (bool, bool) {
        let v = ptr(wv);
        let (camera, mic): (isize, isize) = unsafe { (msg_send![v, cameraCaptureState], msg_send![v, microphoneCaptureState]) };
        (camera != 0, mic != 0)
    }

    /// Whether the page has an address: a view whose only load became a download has none.
    pub fn has_url(wv: &WebView) -> bool {
        let url: *mut AnyObject = unsafe { msg_send![ptr(wv), URL] };
        !url.is_null()
    }

    /// A real mouse click at (x, y) in the page's CSS pixels, sent straight to the web view: the page sees it as the
    /// user's own (isTrusted), and the user's own cursor doesn't move. Needs the view to be in a window.
    pub fn real_click(wv: &impl PageView, x: f64, y: f64, right: bool, clicks: isize) -> Result<(), String> {
        use objc2::class;
        use objc2_foundation::{NSPoint, NSRect};
        let v = ptr(wv);
        unsafe {
            let window: *mut AnyObject = msg_send![v, window];
            if window.is_null() {
                return Err("the tab isn't in a window".into());
            }
            let zoom: f64 = msg_send![v, pageZoom];
            let bounds: NSRect = msg_send![v, bounds];
            let flipped: bool = msg_send![v, isFlipped];
            let (px, py) = (x * zoom, y * zoom);
            let press = |local: NSPoint| {
                if clicks > 0 && !right {
                    note_press(window, msg_send![v, convertPoint: local, toView: std::ptr::null_mut::<AnyObject>()]);
                }
            };
            if crate::chromium_view::click_beside_devtools(v, px, py, right, clicks) {
                press(NSPoint::new(bounds.size.width / 2.0, bounds.size.height / 2.0));
                return Ok(());
            }
            if px < 0.0 || py < 0.0 || px > bounds.size.width || py > bounds.size.height {
                return Err("the point is outside the tab's visible area".into());
            }
            let local = NSPoint::new(px, if flipped { py } else { bounds.size.height - py });
            press(local);
            let at: NSPoint = msg_send![v, convertPoint: local, toView: std::ptr::null_mut::<AnyObject>()];
            let number: isize = msg_send![window, windowNumber];
            let info: *mut AnyObject = msg_send![class!(NSProcessInfo), processInfo];
            let now: f64 = msg_send![info, systemUptime];
            // NSEventType: 1/2 left down/up, 3/4 right down/up, 5 moved.
            let event = |kind: usize, count: isize| -> *mut AnyObject {
                msg_send![class!(NSEvent), mouseEventWithType: kind, location: at, modifierFlags: 0usize, timestamp: now,
                    windowNumber: number, context: std::ptr::null_mut::<AnyObject>(), eventNumber: 0isize, clickCount: count, pressure: 1.0f32]
            };
            let moved = event(5, 0);
            let v = crate::chromium_view::event_view(v, Some(at));
            let _: () = msg_send![v, mouseMoved: moved];
            // clicks 0: only the move (a hover).
            for n in 1..=clicks {
                let (down, up) = if right { (event(3, n), event(4, n)) } else { (event(1, n), event(2, n)) };
                if down.is_null() || up.is_null() {
                    return Err("couldn't make the mouse event".into());
                }
                if right {
                    let _: () = msg_send![v, rightMouseDown: down];
                    let _: () = msg_send![v, rightMouseUp: up];
                } else {
                    let _: () = msg_send![v, mouseDown: down];
                    let _: () = msg_send![v, mouseUp: up];
                }
            }
        }
        Ok(())
    }

    thread_local! {
        /// Pages that came back with an earlier page's history: they never send that history's forms again.
        static BROUGHT_BACK: std::cell::RefCell<std::collections::HashSet<usize>> = std::cell::RefCell::default();
    }

    /// The page's back list, scroll positions and typed text, as WebKit writes them down. None: it has been nowhere.
    pub fn page_history(wv: &WebView) -> Option<Vec<u8>> {
        use objc2::{class, sel};
        let v = ptr(wv);
        if crate::chromium_view::shows(wv) {
            return crate::chromium_view::kept_history(wv);
        }
        unsafe {
            let can: bool = msg_send![v, respondsToSelector: sel!(interactionState)];
            let list: *mut AnyObject = msg_send![v, backForwardList];
            let here: *mut AnyObject = msg_send![list, currentItem];
            if !can || here.is_null() {
                return None;
            }
            let state: *mut AnyObject = msg_send![v, interactionState];
            let is_data: bool = !state.is_null() && msg_send![state, isKindOfClass: class!(NSData)];
            is_data.then(|| (*state.cast::<objc2_foundation::NSData>()).to_vec())
        }
    }

    /// Opens a page where `page_history` left it. False: WebKit couldn't read it, and nothing loads.
    pub fn restore_page_history(wv: &WebView, history: &[u8]) -> bool {
        use objc2::sel;
        let v = ptr(wv);
        unsafe {
            let can: bool = msg_send![v, respondsToSelector: sel!(setInteractionState:)];
            if !can {
                return false;
            }
            BROUGHT_BACK.with_borrow_mut(|b| b.insert(v as usize));
            let _: () = msg_send![v, setInteractionState: &*objc2_foundation::NSData::with_bytes(history)];
            let list: *mut AnyObject = msg_send![v, backForwardList];
            let here: *mut AnyObject = msg_send![list, currentItem];
            !here.is_null()
        }
    }

    pub fn forget_page_history(wv: &WebView) {
        let v = ptr(wv) as usize;
        BROUGHT_BACK.with_borrow_mut(|b| b.remove(&v));
        CLOSING.with_borrow_mut(|c| c.remove(&v));
        LEAVES_FREELY.with_borrow_mut(|l| l.remove(&v));
    }

    thread_local! {
        /// Pages being asked whether they may close, and what to do once they may.
        static CLOSING: std::cell::RefCell<std::collections::HashMap<usize, (u64, Box<dyn FnOnce(bool)>)>> = std::cell::RefCell::default();
        /// Pages that an agent just sent elsewhere: nobody is there to answer for them.
        static LEAVES_FREELY: std::cell::RefCell<std::collections::HashMap<usize, std::time::Instant>> = std::cell::RefCell::default();
    }

    /// The number of the last question to a page whether it may close.
    static CLOSINGS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

    /// What to do once this page may close, if it's still waited for (and, with a number, if it's that question).
    fn closing(page: usize, number: Option<u64>) -> Option<Box<dyn FnOnce(bool)>> {
        CLOSING.with_borrow_mut(|c| c.get(&page).is_some_and(|(n, _)| number.is_none_or(|m| m == *n)).then(|| c.remove(&page)).flatten().map(|(_, f)| f))
    }

    /// WebKit gives a page 50 ms to object, too few on a busy Mac. So once it's over, the page gets something else to do,
    /// which it only gets to after its objection. One that hangs closes after a second.
    fn close_when_heard(page: *mut AnyObject) {
        let id = page as usize;
        let Some(number) = CLOSING.with_borrow(|c| c.get(&id).map(|(n, _)| *n)) else { return };
        let go = move || {
            if let Some(close) = closing(id, Some(number)) {
                close(true);
            }
        };
        let heard = block2::RcBlock::new(move |_: *mut AnyObject, _: *mut AnyObject| go());
        unsafe {
            let _: () = msg_send![page, evaluateJavaScript: &*objc2_foundation::NSString::from_str("1"), completionHandler: &*heard];
        }
        in_a_second(go);
    }

    /// True: the page may close now. False: it's being asked, and `then` hears true if it may, or false if it's a page out
    /// of sight that has a question to ask. Asking again before it has answered closes it.
    pub fn may_close(wv: &WebView, then: impl FnOnce(bool) + 'static) -> bool {
        use objc2::sel;
        if crate::chromium_view::shows(wv) {
            return crate::chromium_view::may_close(wv, then);
        }
        let v = ptr(wv);
        let again = closing(v as usize, None).is_some();
        unsafe {
            let can: bool = msg_send![v, respondsToSelector: sel!(_tryClose)];
            if again || !can {
                return true;
            }
            let number = CLOSINGS.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            CLOSING.with_borrow_mut(|c| c.insert(v as usize, (number, Box::new(then))));
            let now: bool = msg_send![v, _tryClose];
            if now {
                CLOSING.with_borrow_mut(|c| c.remove(&(v as usize)));
            }
            now
        }
    }

    /// An agent sends this page elsewhere, so it isn't asked about what it hasn't saved.
    pub fn leave_freely(wv: &WebView) {
        LEAVES_FREELY.with_borrow_mut(|l| l.insert(ptr(wv) as usize, std::time::Instant::now()));
    }

    /// Whether to stop a page from sending a form again: an order or a payment must not go out twice because a tab woke
    /// up. The page itself is asked for afresh instead.
    pub fn resubmitting(v: &AnyObject, url: &str, main: bool) -> bool {
        use objc2::{class, sel};
        use objc2_foundation::NSString;
        if !BROUGHT_BACK.with_borrow(|b| b.contains(&(v as *const AnyObject as usize))) {
            return false;
        }
        if main {
            unsafe {
                let u: *mut AnyObject = msg_send![class!(NSURL), URLWithString: &*NSString::from_str(url)];
                if !u.is_null() {
                    let request: *mut AnyObject = msg_send![class!(NSURLRequest), requestWithURL: u];
                    let _: () = msg_send![v, performSelector: sel!(loadRequest:), withObject: request, afterDelay: 0.0f64];
                }
            }
        }
        true
    }

    /// Mute a page whatever it plays with (frames and Web Audio too), also after it goes somewhere else. False: WebKit can't.
    pub fn mute(wv: &WebView, on: bool) -> bool {
        use objc2::sel;
        let v = ptr(wv);
        unsafe {
            let can: bool = msg_send![v, respondsToSelector: sel!(_setPageMuted:)];
            if can {
                let _: () = msg_send![v, _setPageMuted: usize::from(on)];
            }
            can
        }
    }

    type HeldKeys = (objc2::rc::Retained<AnyObject>, Vec<objc2::rc::Retained<AnyObject>>);
    thread_local! {
        /// The key watcher, and what it has kept.
        static HELD: std::cell::RefCell<Option<HeldKeys>> = const { std::cell::RefCell::new(None) };
    }

    /// Keep what's typed from now on for a view that isn't ready to take it (the command bar's first time), until
    /// `give_keys`. Shortcuts with ⌘ go through; after two seconds everything does again.
    pub fn hold_keys() {
        use objc2::{class, rc::Retained};
        if HELD.with_borrow(|h| h.is_some()) {
            return;
        }
        let since = std::time::Instant::now();
        let watch = block2::RcBlock::new(move |event: *mut AnyObject| -> *mut AnyObject {
            // NSEventModifierFlagCommand
            let flags: usize = unsafe { msg_send![event, modifierFlags] };
            if flags & (1 << 20) != 0 || since.elapsed().as_secs() >= 2 {
                return event;
            }
            HELD.with_borrow_mut(|h| match h {
                Some((_, keys)) => {
                    keys.extend(unsafe { Retained::retain(event) });
                    std::ptr::null_mut()
                }
                None => event,
            })
        });
        unsafe {
            // NSEventMaskKeyDown | NSEventMaskKeyUp
            let monitor: *mut AnyObject = msg_send![class!(NSEvent), addLocalMonitorForEventsMatchingMask: (1u64 << 10) | (1u64 << 11), handler: &*watch];
            HELD.with_borrow_mut(|h| *h = Retained::retain(monitor).map(|m| (m, Vec::new())));
        }
    }

    /// Stop holding keys, and give the ones held to whatever has the focus now (`drop_them`: to nobody).
    pub fn give_keys(drop_them: bool) {
        use objc2::class;
        let Some((monitor, keys)) = HELD.with_borrow_mut(|h| h.take()) else { return };
        unsafe {
            let _: () = msg_send![class!(NSEvent), removeMonitor: &*monitor];
            let app: *mut AnyObject = msg_send![class!(NSApplication), sharedApplication];
            for k in keys.iter().filter(|_| !drop_them) {
                let _: () = msg_send![app, postEvent: &**k, atStart: false];
            }
        }
    }

    thread_local! {
        /// When a key held down last repeated.
        static REPEATED: std::cell::Cell<Option<std::time::Instant>> = const { std::cell::Cell::new(None) };
    }

    /// Notes when a held key repeats, for `key_held`.
    pub fn watch_key_repeats() {
        let watch = block2::RcBlock::new(|event: *mut AnyObject| -> *mut AnyObject {
            if unsafe { msg_send![event, isARepeat] } {
                REPEATED.set(Some(std::time::Instant::now()));
            }
            event
        });
        unsafe {
            // NSEventMaskKeyDown
            let _: *mut AnyObject = msg_send![objc2::class!(NSEvent), addLocalMonitorForEventsMatchingMask: 1u64 << 10, handler: &*watch];
        }
        std::mem::forget(watch);
    }

    thread_local! {
        /// The last press of the mouse button: when, in which window (0: unknown) and where in it.
        static PRESSED: std::cell::Cell<Option<(std::time::Instant, usize, objc2_foundation::NSPoint)>> = const { std::cell::Cell::new(None) };
    }

    /// Notes each press of the mouse button, for `take_press`.
    pub fn watch_presses() {
        let watch = block2::RcBlock::new(|event: *mut AnyObject| -> *mut AnyObject {
            unsafe { note_press(msg_send![event, window], msg_send![event, locationInWindow]) };
            event
        });
        unsafe {
            // NSEventMaskLeftMouseDown
            let _: *mut AnyObject = msg_send![objc2::class!(NSEvent), addLocalMonitorForEventsMatchingMask: 1u64 << 1, handler: &*watch];
        }
        std::mem::forget(watch);
    }

    /// An agent's click goes straight to the page, so `watch_presses` doesn't see it.
    fn note_press(window: *mut AnyObject, at: objc2_foundation::NSPoint) {
        PRESSED.set(Some((std::time::Instant::now(), window as usize, at)));
    }

    /// Whether this page was pressed just now. A press counts once. `page` None: any window will do.
    fn pressed(page: Option<*mut AnyObject>) -> bool {
        use objc2_foundation::{NSPoint, NSRect};
        // VoiceOver and Switch Control press without a mouse.
        let helped: bool = unsafe {
            let ws: *mut AnyObject = msg_send![objc2::class!(NSWorkspace), sharedWorkspace];
            let voice: bool = msg_send![ws, isVoiceOverEnabled];
            let switch: bool = msg_send![ws, isSwitchControlEnabled];
            voice || switch
        };
        if helped {
            return true;
        }
        // A busy page can take a while to notice a press.
        let Some((_, window, at)) = PRESSED.get().filter(|(t, ..)| t.elapsed().as_secs() < 5) else { return false };
        let here = page.is_none_or(|v| unsafe {
            let own: *mut AnyObject = msg_send![v, window];
            let p: NSPoint = msg_send![v, convertPoint: at, fromView: std::ptr::null_mut::<AnyObject>()];
            let b: NSRect = msg_send![v, bounds];
            own as usize == window && p.x >= 0.0 && p.y >= 0.0 && p.x <= b.size.width && p.y <= b.size.height
        });
        if here {
            PRESSED.set(None);
        }
        here
    }

    pub fn take_press(page: &impl PageView) -> bool {
        pressed(Some(ptr(page)))
    }

    /// Whether what's running now comes from a key that's being held down, not from a new press.
    pub fn key_held() -> bool {
        // The slowest repeat that macOS offers is one every 2 seconds, but the command follows its own repeat at once.
        REPEATED.get().is_some_and(|t| t.elapsed().as_millis() < 100)
    }

    /// Back to the size before pinching (gestures.pinch_to_zoom).
    pub fn undo_pinch(wv: &WebView) {
        unsafe {
            let now: f64 = msg_send![ptr(wv), magnification];
            if now != 1.0 {
                let _: () = msg_send![ptr(wv), setMagnification: 1.0f64];
            }
        }
    }

    /// Reaches the page ahead of the close, so sound stops before the site's unload code (which can run for 100s of ms).
    pub fn silence(wv: &WebView) {
        use objc2::sel;
        let v = ptr(wv);
        unsafe {
            if msg_send![v, respondsToSelector: sel!(_setPageMuted:)] {
                let _: () = msg_send![v, _setPageMuted: 1usize];
            }
            // A picture-in-picture window can outlive its closed page and keep playing.
            let none: *const AnyObject = std::ptr::null();
            if msg_send![v, respondsToSelector: sel!(pauseAllMediaPlaybackWithCompletionHandler:)] {
                let _: () = msg_send![v, pauseAllMediaPlaybackWithCompletionHandler: none];
            }
            if msg_send![v, respondsToSelector: sel!(closeAllMediaPresentationsWithCompletionHandler:)] {
                let _: () = msg_send![v, closeAllMediaPresentationsWithCompletionHandler: none];
            }
        }
    }

    /// A configuration whose webview shares `with`'s web process (WebKit's related view).
    pub fn sharing_process(with: &WebView) -> objc2::rc::Retained<AnyObject> {
        let config: objc2::rc::Retained<AnyObject> = unsafe { msg_send![objc2::class!(WKWebViewConfiguration), new] };
        relate(&config, with);
        config
    }

    pub fn relate(config: &AnyObject, with: &WebView) {
        unsafe {
            if msg_send![config, respondsToSelector: objc2::sel!(_setRelatedWebView:)] {
                // WebKit throws (macOS 26 aborted Valerie at launch) unless both views use the same process pool and data store.
                let theirs: *mut AnyObject = msg_send![ptr(with), configuration];
                if theirs.is_null() {
                    return;
                }
                let pool: *mut AnyObject = msg_send![theirs, processPool];
                let store: *mut AnyObject = msg_send![theirs, websiteDataStore];
                if !pool.is_null() {
                    let _: () = msg_send![config, setProcessPool: pool];
                }
                if !store.is_null() {
                    let _: () = msg_send![config, setWebsiteDataStore: store];
                }
                let _: () = msg_send![config, _setRelatedWebView: ptr(with)];
            }
        }
    }

    /// One shared WKProcessPool per profile, so tabs in the same profile share WebKit's process pool/caches
    /// instead of creating a brand-new pool for every site.
    fn profile_pool(id: [u8; 16]) -> objc2::rc::Retained<AnyObject> {
        thread_local! {
            static POOLS: std::cell::RefCell<std::collections::HashMap<[u8; 16], objc2::rc::Retained<AnyObject>>> = Default::default();
        }
        POOLS.with(|m| {
            let mut m = m.borrow_mut();
            m.entry(id)
                .or_insert_with(|| unsafe { msg_send![objc2::class!(WKProcessPool), new] })
                .clone()
        })
    }

    /// A configuration with a profile's storage (what wry makes from a data store identifier) and shared process pool.
    pub fn profile_configuration(id: [u8; 16]) -> objc2::rc::Retained<AnyObject> {
        unsafe {
            let config: objc2::rc::Retained<AnyObject> = msg_send![objc2::class!(WKWebViewConfiguration), new];
            let pool = profile_pool(id);
            let _: () = msg_send![&*config, setProcessPool: &*pool];
            let uuid: *mut AnyObject = msg_send![objc2::class!(NSUUID), alloc];
            let uuid: *mut AnyObject = msg_send![uuid, initWithUUIDBytes: id.as_ptr()];
            let store: *mut AnyObject = msg_send![objc2::class!(WKWebsiteDataStore), dataStoreForIdentifier: uuid];
            let _: () = msg_send![uuid, release];
            let _: () = msg_send![&*config, setWebsiteDataStore: store];
            config
        }
    }

    /// Safari's way with hidden tabs: their timers fire less and less often (and suspend on macOS 14+) while out of sight.
    pub fn slow_hidden_timers(config: &AnyObject) {
        unsafe {
            let prefs: *mut AnyObject = msg_send![config, preferences];
            if prefs.is_null() {
                return;
            }
            if msg_send![prefs, respondsToSelector: objc2::sel!(setInactiveSchedulingPolicy:)] {
                // WKInactiveSchedulingPolicy::Throttle (1): throttles hidden pages without stalling cold launch or background eval_js.
                let _: () = msg_send![prefs, setInactiveSchedulingPolicy: 1isize];
            }
            if msg_send![prefs, respondsToSelector: objc2::sel!(_setHiddenPageDOMTimerThrottlingEnabled:)] {
                let _: () = msg_send![prefs, _setHiddenPageDOMTimerThrottlingEnabled: true];
            }
            if msg_send![prefs, respondsToSelector: objc2::sel!(_setHiddenPageDOMTimerThrottlingAutoIncreases:)] {
                let _: () = msg_send![prefs, _setHiddenPageDOMTimerThrottlingAutoIncreases: true];
            }
            if msg_send![prefs, respondsToSelector: objc2::sel!(_setPageVisibilityBasedProcessSuppressionEnabled:)] {
                let _: () = msg_send![prefs, _setPageVisibilityBasedProcessSuppressionEnabled: true];
            }
        }
    }

    /// A hidden page that a program works in: it lies transparent behind everything, so that WebKit and Chromium count it as in
    /// view and don't slow it down. Its own place among the views is kept by an empty one.
    struct Behind {
        place: objc2::rc::Retained<AnyObject>,
        alpha: f64,
        uses: u64,
        /// It was the page in front, of a window that is hidden or minimised.
        front: bool,
        /// Keys went to it.
        keyed: bool,
    }

    thread_local! {
        static BEHIND: std::cell::RefCell<std::collections::HashMap<usize, Behind>> = std::cell::RefCell::default();
        /// Pages whose players wait until somebody looks at them.
        static QUIET: std::cell::RefCell<std::collections::HashMap<usize, Option<objc2::rc::Retained<AnyObject>>>> = std::cell::RefCell::default();
    }

    thread_local!(static STATUS: std::cell::RefCell<std::collections::HashMap<usize, isize>> = std::cell::RefCell::default());

    /// A server answered for this view's page with this HTTP status (0: a new page is asked for).
    pub fn answered(view: &AnyObject, status: isize) {
        STATUS.with_borrow_mut(|s| s.insert(view as *const _ as usize, status));
    }

    /// The HTTP status of this view's page. None: nobody said, or it's in Chromium, whose pages know it themselves.
    pub fn status(wv: &WebView) -> Option<isize> {
        STATUS.with_borrow(|s| s.get(&(ptr(wv) as usize)).copied()).filter(|s| *s > 0)
    }

    /// The browser is fetching a page there, or something that belongs to it.
    pub fn is_loading(wv: &WebView) -> bool {
        unsafe { msg_send![ptr(wv), isLoading] }
    }

    /// Whether it's on the way to another page than the one that shows. None: it can't say.
    pub fn leaving(wv: &WebView) -> Option<bool> {
        let v = ptr(wv);
        if crate::chromium_view::is_page(v) || !unsafe { msg_send![v, respondsToSelector: objc2::sel!(_committedURL)] } {
            return None;
        }
        unsafe {
            let (going, here): (*mut AnyObject, *mut AnyObject) = (msg_send![v, URL], msg_send![v, _committedURL]);
            let same = going == here || !going.is_null() && msg_send![going, isEqual: here];
            let loading: bool = msg_send![v, isLoading];
            Some(loading && !same)
        }
    }

    /// Nobody can see this page: it's hidden, or only a program works in it.
    pub fn out_of_view(view: *mut AnyObject) -> bool {
        BEHIND.with_borrow(|b| b.contains_key(&(view as usize))) || unsafe { msg_send![view, isHiddenOrHasHiddenAncestor] }
    }

    /// The window is there to be seen: open, not minimised, and Valerie isn't hidden (Command-H).
    fn in_view(window: *mut AnyObject) -> bool {
        !window.is_null() && unsafe {
            let mini: bool = msg_send![window, isMiniaturized];
            let shows: bool = msg_send![window, isVisible];
            shows && !mini
        }
    }

    fn full_screen_window(window: *mut AnyObject) -> bool {
        unsafe { (*window).class() }.name().to_string_lossy().contains("FullScreen")
    }

    thread_local!(static ATTIC: std::cell::RefCell<Option<objc2::rc::Retained<AnyObject>>> = const { std::cell::RefCell::new(None) });

    /// A window that nobody can see or click, where pages of a hidden or minimised window go on while a program works in them:
    /// WebKit stops drawing a page whose window isn't there. Its size is the size of the pages' own place.
    fn attic(size: objc2_foundation::NSRect) -> *mut AnyObject {
        use objc2::class;
        use objc2::rc::Retained;
        unsafe {
            let window = ATTIC.with_borrow(Clone::clone).or_else(|| {
                let w: *mut AnyObject = msg_send![class!(NSWindow), alloc];
                let w: *mut AnyObject = msg_send![w, initWithContentRect: size, styleMask: 0usize, backing: 2usize, defer: false];
                let w = Retained::from_raw(w)?;
                let _: () = msg_send![&*w, setReleasedWhenClosed: false];
                let _: () = msg_send![&*w, setCanHide: false];
                let _: () = msg_send![&*w, setAlphaValue: 0.0f64];
                let _: () = msg_send![&*w, setIgnoresMouseEvents: true];
                let _: () = msg_send![&*w, setExcludedFromWindowsMenu: true];
                let _: () = msg_send![&*w, setSharingType: 0usize];
                // On every desktop, not moved by Mission Control, not in the window cycle.
                let _: () = msg_send![&*w, setCollectionBehavior: 1usize | 1 << 4 | 1 << 6];
                let _: () = msg_send![&*w, setAccessibilityHidden: true];
                let inside: *mut AnyObject = msg_send![&*w, contentView];
                let _: () = msg_send![inside, setAutoresizesSubviews: false];
                let center: *mut AnyObject = msg_send![class!(NSNotificationCenter), defaultCenter];
                for name in ["NSApplicationWillUnhideNotification", "NSWindowDidDeminiaturizeNotification", "NSWindowDidBecomeKeyNotification", "NSWindowDidChangeOcclusionStateNotification"] {
                    let block = block2::RcBlock::new(move |_: *mut AnyObject| come_home(name == "NSApplicationWillUnhideNotification"));
                    let _: *mut AnyObject = msg_send![center, addObserverForName: &*NSString::from_str(name), object: std::ptr::null_mut::<AnyObject>(), queue: std::ptr::null_mut::<AnyObject>(), usingBlock: &*block];
                }
                ATTIC.with_borrow_mut(|a| *a = Some(w.clone()));
                Some(w)
            });
            let Some(w) = window else { return std::ptr::null_mut() };
            let _: () = msg_send![&*w, setContentSize: size.size];
            let _: () = msg_send![&*w, orderFrontRegardless];
            msg_send![&*w, contentView]
        }
    }

    /// Pages whose window shows again go back to their place in it. `all`: every window is about to.
    fn come_home(all: bool) {
        let there: Vec<(usize, bool)> = BEHIND.with_borrow(|b| {
            b.iter().filter(|(v, b)| unsafe {
                let (own, now): (*mut AnyObject, *mut AnyObject) = (msg_send![&*b.place, window], msg_send![**v as *mut AnyObject, window]);
                own != now && !own.is_null() && (all || in_view(own))
            }).map(|(v, b)| (*v, b.front)).collect()
        });
        for (v, front) in there {
            let v = v as *mut AnyObject;
            put_back(v, front);
            unseen(v, false, false);
        }
    }

    /// A program works in this page: for a minute it runs as fast as a page in front. `quiet`: its players wait, as nobody has looked at it yet.
    pub fn agent_at_work(wv: &WebView, quiet: bool) {
        use objc2::class;
        let Some(view) = (unsafe { objc2::rc::Retained::retain(ptr(wv)) }) else { return };
        let v = objc2::rc::Retained::as_ptr(&view) as *mut AnyObject;
        let key = v as usize;
        let null = std::ptr::null_mut::<AnyObject>();
        let window: *mut AnyObject = unsafe { msg_send![v, window] };
        let away = !in_view(window);
        let back = BEHIND.with_borrow(|b| b.get(&key).map(|b| b.front));
        if back.is_none() || away {
            unsafe {
                let sup: *mut AnyObject = msg_send![v, superview];
                let hidden: bool = msg_send![v, isHidden];
                let keys: *mut AnyObject = if window.is_null() { null } else { msg_send![window, firstResponder] };
                let keyed = keys == v;
                // A page that fills the screen has a window of WebKit's.
                if sup.is_null() || !away && !hidden || away && (window.is_null() || crate::chromium_view::is_page(v) || full_screen_window(window)) {
                    return;
                }
                if back.is_none() {
                    let place: *mut AnyObject = msg_send![class!(NSView), new];
                    let Some(place) = objc2::rc::Retained::from_raw(place) else { return };
                    let _: () = msg_send![&*place, setHidden: true];
                    let alpha: f64 = msg_send![v, alphaValue];
                    BEHIND.with_borrow_mut(|b| b.insert(key, Behind { place: place.clone(), alpha, uses: 0, front: !hidden, keyed }));
                    unseen(v, true, quiet);
                    let _: () = msg_send![sup, replaceSubview: v, with: &*place];
                    let _: () = msg_send![v, setAlphaValue: 0.0f64];
                    let _: () = msg_send![v, setAccessibilityHidden: true];
                }
                let home = if away {
                    let size: objc2_foundation::NSRect = msg_send![sup, bounds];
                    attic(size)
                } else {
                    sup
                };
                let _: () = msg_send![home, addSubview: v, positioned: -1isize, relativeTo: null];
            }
            stay_drawn_when_covered(wv);
            if quiet {
                hush(v, true);
            }
            let _: () = unsafe { msg_send![v, setHidden: false] };
        } else {
            unseen(v, true, quiet);
            if quiet {
                hush(v, true);
            }
        }
        let n = BEHIND.with_borrow_mut(|b| b.get_mut(&key).map(|b| { b.uses += 1; b.uses }));
        let page = objc2::rc::Weak::from_retained(&view);
        later(60_000, move || {
            if let Some(view) = page.load().filter(|_| BEHIND.with_borrow(|b| b.get(&key).map(|b| b.uses) == n)) {
                let v = objc2::rc::Retained::as_ptr(&view) as *mut AnyObject;
                let front = BEHIND.with_borrow(|b| b.get(&key).is_some_and(|b| b.front));
                unseen(v, !front, false);
                put_back(v, front);
                later(500, move || {
                    if BEHIND.with_borrow(|b| !b.contains_key(&key)) {
                        unseen(objc2::rc::Retained::as_ptr(&view) as *mut AnyObject, false, false);
                    }
                });
            }
        });
    }

    /// Tells the page's own script, which then doesn't take "in view" for somebody looking. `hold`: its players wait.
    fn unseen(v: *mut AnyObject, on: bool, hold: bool) {
        let js = objc2_foundation::NSString::from_str(&format!("window.__valerie && __valerie.unseen && __valerie.unseen({on}, {hold})"));
        let _: () = unsafe { msg_send![v, evaluateJavaScript: &*js, completionHandler: std::ptr::null_mut::<AnyObject>()] };
    }

    /// Said again in each page that loads there, before the page's own scripts.
    pub const HOLD_PLAYERS: &str = "window.__valerie && __valerie.unseen && __valerie.unseen(true, true)";

    /// Players in the page wait (or go on), in its frames and in pages that load there later too. False: nothing changed.
    fn hush(v: *mut AnyObject, on: bool) -> bool {
        use objc2::{class, sel};
        use objc2::rc::Retained;
        let key = v as usize;
        let known = QUIET.with_borrow(|q| q.contains_key(&key));
        if known == on {
            return false;
        }
        unsafe {
            if crate::chromium_view::is_page(v) {
                // Players in its frames can't be told to wait: they're silent.
                let _: () = msg_send![v, _setPageMuted: usize::from(on)];
                crate::chromium_view::hold_players(v, on);
                QUIET.with_borrow_mut(|q| if on { q.insert(key, None); } else { q.remove(&key); });
            } else {
                let config: *mut AnyObject = msg_send![v, configuration];
                let scripts: *mut AnyObject = msg_send![config, userContentController];
                if on {
                    let source = objc2_foundation::NSString::from_str(HOLD_PLAYERS);
                    let script: *mut AnyObject = msg_send![class!(WKUserScript), alloc];
                    let script: *mut AnyObject = msg_send![script, initWithSource: &*source, injectionTime: 0isize, forMainFrameOnly: true];
                    let script = Retained::from_raw(script);
                    if let Some(s) = &script {
                        let _: () = msg_send![scripts, addUserScript: &**s];
                    }
                    QUIET.with_borrow_mut(|q| q.insert(key, script));
                } else if let Some(s) = QUIET.with_borrow_mut(|q| q.remove(&key)).flatten() {
                    if msg_send![scripts, respondsToSelector: sel!(_removeUserScript:)] {
                        let _: () = msg_send![scripts, _removeUserScript: &*s];
                    }
                }
                if msg_send![v, respondsToSelector: sel!(setAllMediaPlaybackSuspended:completionHandler:)] {
                    let _: () = msg_send![v, setAllMediaPlaybackSuspended: on, completionHandler: std::ptr::null_mut::<AnyObject>()];
                }
            }
        }
        true
    }

    fn put_back(v: *mut AnyObject, shown: bool) {
        let Some(b) = BEHIND.with_borrow_mut(|b| b.remove(&(v as usize))) else { return };
        unsafe {
            let sup: *mut AnyObject = msg_send![&*b.place, superview];
            if !shown {
                let _: () = msg_send![v, setHidden: true];
            }
            if !sup.is_null() {
                let _: () = msg_send![sup, replaceSubview: &*b.place, with: v];
            }
            // Unless something faded it in meanwhile.
            let alpha: f64 = msg_send![v, alphaValue];
            if alpha == 0.0 {
                let _: () = msg_send![v, setAlphaValue: b.alpha];
            }
            let _: () = msg_send![v, setAccessibilityHidden: false];
            let pause = super::PAUSE_WHEN_COVERED.load(std::sync::atomic::Ordering::Relaxed);
            if (!shown || pause) && msg_send![v, respondsToSelector: objc2::sel!(_setWindowOcclusionDetectionEnabled:)] {
                let _: () = msg_send![v, _setWindowOcclusionDetectionEnabled: true];
            }
            if shown && b.keyed && !sup.is_null() {
                let window: *mut AnyObject = msg_send![sup, window];
                if !window.is_null() {
                    let _: bool = msg_send![window, makeFirstResponder: v];
                }
            }
        }
        // The attic goes too when nothing is left in it.
        if let Some(w) = ATTIC.with_borrow(Clone::clone) {
            unsafe {
                let inside: *mut AnyObject = msg_send![&*w, contentView];
                let pages: *mut AnyObject = msg_send![inside, subviews];
                let n: usize = msg_send![pages, count];
                if n == 0 {
                    let _: () = msg_send![&*w, orderOut: std::ptr::null_mut::<AnyObject>()];
                }
            }
        }
    }

    /// wry is about to show or hide a page, or closes it (None). True: it stays as it is, out of view and at work.
    pub fn showing(v: &AnyObject, on: Option<bool>) -> bool {
        let v = v as *const AnyObject as *mut AnyObject;
        let behind = BEHIND.with_borrow(|b| b.contains_key(&(v as usize)));
        match on {
            Some(false) => {
                BEHIND.with_borrow_mut(|b| {
                    if let Some(b) = b.get_mut(&(v as usize)) {
                        b.front = false;
                    }
                });
                return behind;
            }
            Some(true) => {
                put_back(v, true);
                if hush(v, false) || behind {
                    unseen(v, false, false);
                }
            }
            None => {
                note_closing(v);
                STATUS.with_borrow_mut(|s| s.remove(&(v as usize)));
                QUIET.with_borrow_mut(|q| q.remove(&(v as usize)));
                if let Some(b) = BEHIND.with_borrow_mut(|b| b.remove(&(v as usize))) {
                    let _: () = unsafe { msg_send![&*b.place, removeFromSuperview] };
                }
            }
        }
        false
    }

    /// WebKit's web processes for a view: the page's own, and the one a page on its way here loads in.
    fn page_processes(v: *mut AnyObject) -> Vec<u32> {
        let mut out = Vec::new();
        unsafe {
            if msg_send![v, respondsToSelector: objc2::sel!(_webProcessIdentifier)] {
                let pid: i32 = msg_send![v, _webProcessIdentifier];
                out.push(pid);
            }
            if msg_send![v, respondsToSelector: objc2::sel!(_provisionalWebProcessIdentifier)] {
                let pid: i32 = msg_send![v, _provisionalWebProcessIdentifier];
                out.push(pid);
            }
        }
        out.into_iter().filter(|p| *p > 0).map(|p| p as u32).collect()
    }

    pub fn processes_of(wv: &WebView) -> Vec<u32> {
        page_processes(ptr(wv))
    }

    /// `then` runs on the main thread once a page that closed has had its time to finish.
    pub fn when_pages_close(then: impl Fn() + 'static) {
        ON_CLOSED.with_borrow_mut(|c| *c = Some(std::rc::Rc::new(then)));
    }

    /// These processes' page has closed.
    fn note_closed(pids: Vec<u32>) {
        if pids.is_empty() {
            return;
        }
        let at = std::time::Instant::now();
        CLOSED_PAGES.with_borrow_mut(|c| c.extend(pids.into_iter().map(|p| (p, at))));
        later(super::CLOSING_TIME.as_millis() as i64 + 500, || {
            if let Some(then) = ON_CLOSED.with_borrow(|c| c.clone()) {
                then();
            }
        });
    }

    pub fn popup_processes() -> Vec<u32> {
        POPUPS.with_borrow(|p| p.iter().filter_map(|(_, v)| v.load()).flat_map(|v| page_processes(objc2::rc::Retained::as_ptr(&v) as *mut AnyObject)).collect())
    }

    /// A site's page is about to close: remember its process (an extension's page may share one with its background, so not those).
    fn note_closing(v: *mut AnyObject) {
        let site = unsafe {
            let url: *mut AnyObject = msg_send![v, URL];
            let s: *mut NSString = if url.is_null() { std::ptr::null_mut() } else { msg_send![url, absoluteString] };
            !s.is_null() && (*s).to_string().starts_with("http")
        };
        if site {
            note_closed(page_processes(v));
        }
    }

    /// The processes of pages that have had their time to close, each given once.
    pub fn closed_pages() -> Vec<u32> {
        CLOSED_PAGES.with_borrow_mut(|c| {
            let (due, wait): (Vec<_>, Vec<_>) = c.drain(..).partition(|(_, at)| at.elapsed() >= super::CLOSING_TIME);
            *c = wait;
            due.into_iter().map(|(p, _)| p).collect()
        })
    }

    /// Ask WebKit to collect freed JS objects and clear its unused WebProcess cache in this view's process pool.
    pub fn reclaim_memory(wv: &WebView) {
        let v = ptr(wv);
        unsafe {
            let cfg: *mut AnyObject = msg_send![v, configuration];
            if cfg.is_null() {
                return;
            }
            let pool: *mut AnyObject = msg_send![cfg, processPool];
            if pool.is_null() {
                return;
            }
            if msg_send![pool, respondsToSelector: objc2::sel!(_garbageCollectJavaScriptObjects)] {
                let _: () = msg_send![pool, _garbageCollectJavaScriptObjects];
            }
            if msg_send![pool, respondsToSelector: objc2::sel!(_clearWebProcessCache)] {
                let _: () = msg_send![pool, _clearWebProcessCache];
            }
        }
    }

    fn hex_rgb(hex: &str) -> Option<(f64, f64, f64)> {
        let h = hex.trim().trim_start_matches('#');
        if h.len() == 6 && h.is_ascii() {
            let r = u8::from_str_radix(&h[0..2], 16).ok()? as f64 / 255.0;
            let g = u8::from_str_radix(&h[2..4], 16).ok()? as f64 / 255.0;
            let b = u8::from_str_radix(&h[4..6], 16).ok()? as f64 / 255.0;
            Some((r, g, b))
        } else {
            None
        }
    }

    /// Set the view's under-page background colour (macOS 12+) so a loading tab matches the theme instead of flashing white.
    pub fn set_under_page_color(wv: &WebView, hex: &str) {
        let Some((r, g, b)) = hex_rgb(hex) else { return };
        let v = ptr(wv);
        unsafe {
            if msg_send![v, respondsToSelector: objc2::sel!(setUnderPageBackgroundColor:)] {
                let color: *mut AnyObject = msg_send![objc2::class!(NSColor), colorWithSRGBRed: r, green: g, blue: b, alpha: 1.0f64];
                let _: () = msg_send![v, setUnderPageBackgroundColor: color];
            }
        }
    }

    /// Set alpha immediately without CoreAnimation (used to hide an unpainted new tab while keeping `isHidden = false`).
    pub fn set_alpha_immediate(wv: &WebView, alpha: f64) {
        let v = ptr(wv);
        unsafe {
            let _: () = msg_send![v, setAlphaValue: alpha];
        }
    }

    /// Toggle WebKit's window occlusion detection (false = draw even when covered; true = pause when hidden/covered).
    pub fn set_occlusion_detection(wv: &WebView, enabled: bool) {
        use objc2::sel;
        let v = ptr(wv);
        unsafe {
            if msg_send![v, respondsToSelector: sel!(_setWindowOcclusionDetectionEnabled:)] {
                let _: () = msg_send![v, _setWindowOcclusionDetectionEnabled: enabled];
            }
        }
    }

    /// WebKit counts a page in a covered window, or one on another desktop, as hidden and drops what it drew; this
    /// makes it draw as if in view, so Mission Control and switching desktops never show it grey.
    pub fn stay_drawn_when_covered(wv: &WebView) {
        use objc2::sel;
        let v = ptr(wv);
        unsafe {
            if msg_send![v, respondsToSelector: sel!(_setWindowOcclusionDetectionEnabled:)] {
                let _: () = msg_send![v, _setWindowOcclusionDetectionEnabled: false];
            }
        }
    }

    /// Calls `f(true)` when the window becomes fully covered or moves off screen (another desktop, another app over
    /// it), `f(false)` when part of it shows again.
    pub fn watch_window_covered(window: &tao::window::Window, f: impl Fn(bool) + 'static) {
        use objc2::class;
        use objc2_foundation::NSString;
        use tao::platform::macos::WindowExtMacOS;
        let w = window.ns_window() as *mut AnyObject;
        let block = block2::RcBlock::new(move |_note: *mut AnyObject| {
            // NSWindowOcclusionStateVisible
            let state: usize = unsafe { msg_send![w, occlusionState] };
            f(state & 2 == 0);
        });
        unsafe {
            let center: *mut AnyObject = msg_send![class!(NSNotificationCenter), defaultCenter];
            let name = NSString::from_str("NSWindowDidChangeOcclusionStateNotification");
            let _: *mut AnyObject = msg_send![center, addObserverForName: &*name, object: w, queue: std::ptr::null_mut::<AnyObject>(), usingBlock: &*block];
        }
    }

    /// Tells the sidebar (`swipePhase(1 | 8 | 16)`) when fingers start a trackpad scroll and when they lift, so it can
    /// tell a new swipe from the last one's momentum without guessing. Runs before WebKit sees the event, so the
    /// sidebar hears the start before that scroll's first wheel event.
    pub fn watch_scroll_phases(wv: &WebView) {
        use objc2::class;
        use objc2_foundation::NSString;
        let v = ptr(wv);
        let watch = block2::RcBlock::new(move |event: *mut AnyObject| -> *mut AnyObject {
            unsafe {
                // NSEventPhaseBegan, Ended, Cancelled; momentum events have phase 0.
                let phase: usize = msg_send![event, phase];
                if matches!(phase, 1 | 8 | 16) {
                    let window: *mut AnyObject = msg_send![event, window];
                    let mine: *mut AnyObject = msg_send![v, window];
                    if !window.is_null() && window == mine {
                        let js = NSString::from_str(&format!("window.swipePhase && swipePhase({phase})"));
                        let _: () = msg_send![v, evaluateJavaScript: &*js, completionHandler: std::ptr::null_mut::<AnyObject>()];
                    }
                }
            }
            event
        });
        unsafe {
            let _: *mut AnyObject = msg_send![class!(NSEvent), addLocalMonitorForEventsMatchingMask: 1u64 << 22, handler: &*watch];
        }
    }

    /// WebKit draws a page's gradient 512 points past the window's edges, for pages that bounce when scrolled. That costs 21 MB in a
    /// full-screen window, and the sidebar's page never scrolls.
    pub fn draw_only_inside(wv: &WebView) {
        let v = ptr(wv);
        unsafe {
            if msg_send![v, respondsToSelector: objc2::sel!(_setBackgroundExtendsBeyondPage:)] {
                let _: () = msg_send![v, _setBackgroundExtendsBeyondPage: false];
            }
        }
    }

    /// Re-adding a subview moves it to the top of its siblings.
    pub fn bring_to_front(wv: &WebView) {
        let v = ptr(wv);
        unsafe {
            let sup: *mut AnyObject = msg_send![v, superview];
            if !sup.is_null() {
                let _: () = msg_send![sup, addSubview: v, positioned: 1isize, relativeTo: std::ptr::null_mut::<AnyObject>()];
            }
        }
    }

    /// Back under every other view, but above the frosted glass when there is some.
    pub fn send_to_back(wv: &WebView) {
        let v = ptr(wv);
        unsafe {
            let sup: *mut AnyObject = msg_send![v, superview];
            if sup.is_null() {
                return;
            }
            let glass = EFFECT.with(|e| e.get());
            let glass_here = !glass.is_null() && {
                let gs: *mut AnyObject = msg_send![glass, superview];
                gs == sup
            };
            if glass_here {
                let _: () = msg_send![sup, addSubview: v, positioned: 1isize, relativeTo: glass];
            } else {
                let _: () = msg_send![sup, addSubview: v, positioned: -1isize, relativeTo: std::ptr::null_mut::<AnyObject>()];
            }
        }
    }

    pub fn round_corners(wv: &WebView, radius: f64, corners: super::Corners) {
        // CACornerMask bits: MinXMinY=1, MaxXMinY=2, MinXMaxY=4, MaxXMaxY=8.
        let v = ptr(wv);
        unsafe {
            let _: () = msg_send![v, setWantsLayer: true];
            let layer: *mut AnyObject = msg_send![v, layer];
            if layer.is_null() {
                return;
            }
            let flipped: bool = msg_send![layer, isGeometryFlipped];
            let top = if flipped { 1usize | 2 } else { 4usize | 8 };
            let mask = match corners {
                super::Corners::None => 0,
                super::Corners::All => 15,
                super::Corners::Left => 1 | 4,
                super::Corners::Right => 2 | 8,
                super::Corners::Top => top,
            };
            let r = if mask == 0 { 0.0 } else { radius };
            let _: () = msg_send![layer, setCornerRadius: r];
            let _: () = msg_send![layer, setMaskedCorners: mask];
            let _: () = msg_send![layer, setMasksToBounds: r > 0.0];
        }
    }

    pub fn follow_window(wv: &WebView, follow: super::Follow) {
        use super::Follow;
        let v = ptr(wv);
        unsafe {
            let sup: *mut AnyObject = msg_send![v, superview];
            if sup.is_null() {
                return;
            }
            // Which margins and sizes stretch: (left, width, right, top, height, bottom).
            let (l, w, r, t, h, b) = match follow {
                Follow::Fill => (false, true, false, false, true, false),
                Follow::Pane { first, last } => (!first, true, !last, false, true, false),
                Follow::Top => (false, true, false, false, false, true),
                Follow::Bottom => (false, true, false, true, false, false),
                Follow::TopRight => (true, false, false, false, false, true),
                Follow::Side { right } => (right, false, !right, false, true, false),
            };
            let flipped: bool = msg_send![sup, isFlipped];
            let (min_y, max_y) = if flipped { (t, b) } else { (b, t) };
            // NSViewMinXMargin=1, WidthSizable=2, MaxXMargin=4, MinYMargin=8, HeightSizable=16, MaxYMargin=32.
            let mask = [l, w, r, min_y, h, max_y].iter().enumerate().fold(0usize, |m, (i, on)| if *on { m | 1 << i } else { m });
            let _: () = msg_send![v, setAutoresizingMask: mask];
        }
    }

    /// Run `f` inside an NSAnimationContext group so `animator` property changes ease over `secs`.
    unsafe fn animate(secs: f64, f: impl FnOnce()) {
        animate_curve(secs, "easeInEaseOut", f)
    }

    /// `animate` with a named CAMediaTimingFunction curve.
    unsafe fn animate_curve(secs: f64, curve: &str, f: impl FnOnce()) {
        use objc2::class;
        let ctx_cls = class!(NSAnimationContext);
        let _: () = msg_send![ctx_cls, beginGrouping];
        let ctx: *mut AnyObject = msg_send![ctx_cls, currentContext];
        let _: () = msg_send![ctx, setDuration: secs];
        let name = objc2_foundation::NSString::from_str(curve);
        let tf: *mut AnyObject = msg_send![class!(CAMediaTimingFunction), functionWithName: &*name];
        let _: () = msg_send![ctx, setTimingFunction: tf];
        f();
        let _: () = msg_send![ctx_cls, endGrouping];
    }

    /// Same coordinate maths as wry's set_bounds, but through the view's animator.
    pub fn animate_bounds(wv: &WebView, x: f64, y: f64, w: f64, h: f64, secs: f64) -> bool {
        use objc2_foundation::{NSPoint, NSRect, NSSize};
        let v = ptr(wv);
        unsafe {
            let sup: *mut AnyObject = msg_send![v, superview];
            if sup.is_null() {
                return false;
            }
            let flipped: bool = msg_send![sup, isFlipped];
            let frame: NSRect = msg_send![sup, frame];
            let oy = if flipped { y } else { frame.size.height - y - h };
            let target = NSRect::new(NSPoint::new(x, oy), NSSize::new(w.round(), h.round()));
            // Ease-out: a press mid-slide turns around at full speed instead of stalling at the start of an ease-in.
            animate_curve(secs, "easeOut", || {
                let animator: *mut AnyObject = msg_send![v, animator];
                let _: () = msg_send![animator, setFrame: target];
            });
        }
        true
    }

    pub fn set_alpha(wv: &WebView, alpha: f64, secs: f64) {
        let v = ptr(wv);
        unsafe {
            // layout runs on every resize event; don't start an animation that changes nothing.
            let now: f64 = msg_send![v, alphaValue];
            if (now - alpha).abs() < 0.001 {
                return;
            }
            animate(secs, || {
                let animator: *mut AnyObject = msg_send![v, animator];
                let _: () = msg_send![animator, setAlphaValue: alpha];
            });
        }
    }

    pub fn fade_in(wv: &WebView, secs: f64) {
        let v = ptr(wv);
        unsafe {
            let _: () = msg_send![v, setAlphaValue: 0.0f64];
            animate(secs, || {
                let animator: *mut AnyObject = msg_send![v, animator];
                let _: () = msg_send![animator, setAlphaValue: 1.0f64];
            });
        }
    }

    /// A PNG as a JPEG, which is a fraction of its size for a page with photos.
    pub fn jpeg(png: &[u8]) -> Option<Vec<u8>> {
        use objc2::class;
        unsafe {
            let data: *mut AnyObject = msg_send![class!(NSData), dataWithBytes: png.as_ptr() as *const std::ffi::c_void, length: png.len()];
            let rep: *mut AnyObject = msg_send![class!(NSBitmapImageRep), imageRepWithData: data];
            let props: *mut AnyObject = msg_send![class!(NSDictionary), dictionary];
            // NSBitmapImageFileTypeJPEG = 3
            let jpeg: *mut AnyObject = msg_send![rep, representationUsingType: 3usize, properties: props];
            if jpeg.is_null() {
                return None;
            }
            let (len, bytes): (usize, *const u8) = (msg_send![jpeg, length], msg_send![jpeg, bytes]);
            Some(std::slice::from_raw_parts(bytes, len).to_vec())
        }
    }

    pub fn snapshot(wv: &impl PageView, width: f64, done: impl FnOnce(Result<Vec<u8>, String>) + 'static) {
        use objc2::class;
        let v = ptr(wv);
        let done = std::cell::RefCell::new(Some(done));
        let block = block2::RcBlock::new(move |image: *mut AnyObject, _error: *mut AnyObject| {
            let Some(done) = done.borrow_mut().take() else { return };
            if image.is_null() {
                return done(Err("the page could not be captured (is the tab loaded?)".into()));
            }
            unsafe {
                let tiff: *mut AnyObject = msg_send![image, TIFFRepresentation];
                let rep: *mut AnyObject = msg_send![class!(NSBitmapImageRep), imageRepWithData: tiff];
                let props: *mut AnyObject = msg_send![class!(NSDictionary), dictionary];
                // NSBitmapImageFileTypePNG = 4
                let png: *mut AnyObject = msg_send![rep, representationUsingType: 4usize, properties: props];
                if png.is_null() {
                    return done(Err("PNG encoding failed".into()));
                }
                let len: usize = msg_send![png, length];
                let bytes: *const u8 = msg_send![png, bytes];
                done(Ok(std::slice::from_raw_parts(bytes, len).to_vec()))
            }
        });
        unsafe {
            let cfg: *mut AnyObject = msg_send![class!(WKSnapshotConfiguration), new];
            let n: *mut AnyObject = msg_send![class!(NSNumber), numberWithDouble: width];
            let _: () = msg_send![cfg, setSnapshotWidth: n];
            let _: () = msg_send![v, takeSnapshotWithConfiguration: cfg, completionHandler: &*block];
            let _: () = msg_send![cfg, release];
        }
    }

    /// The whole page, top to bottom, as a PNG: WebKit makes a PDF of all of it, which is drawn at up to 2× (fewer for very
    /// long pages, to stay near 30 million pixels).
    pub fn snapshot_full(wv: &impl PageView, done: impl FnOnce(Result<Vec<u8>, String>) + 'static) {
        use objc2::class;
        use objc2_foundation::{NSRect, NSSize};
        let v = ptr(wv);
        let done = std::cell::RefCell::new(Some(done));
        let block = block2::RcBlock::new(move |pdf: *mut AnyObject, _error: *mut AnyObject| {
            let Some(done) = done.borrow_mut().take() else { return };
            if pdf.is_null() {
                return done(Err("the page could not be captured (is the tab loaded?)".into()));
            }
            unsafe {
                let rep: *mut AnyObject = msg_send![class!(NSPDFImageRep), imageRepWithData: pdf];
                if rep.is_null() {
                    return done(Err("WebKit's picture of the page couldn't be read".into()));
                }
                let bounds: NSRect = msg_send![rep, bounds];
                let (w, h) = (bounds.size.width.max(1.0), bounds.size.height.max(1.0));
                let scale = (30_000_000.0 / (w * h)).sqrt().clamp(0.25, 2.0);
                let image: *mut AnyObject = msg_send![class!(NSImage), alloc];
                let image: *mut AnyObject = msg_send![image, initWithData: pdf];
                // In points: macOS draws them at the screen's scale (2 pixels a point on a Retina screen).
                let screen: *mut AnyObject = msg_send![class!(NSScreen), mainScreen];
                let backing: f64 = if screen.is_null() { 1.0 } else { msg_send![screen, backingScaleFactor] };
                let size = NSSize::new((w * scale / backing.max(1.0)).round(), (h * scale / backing.max(1.0)).round());
                let _: () = msg_send![image, setSize: size];
                // Drawn at that many pixels (TIFFRepresentation would draw one pixel per point).
                let mut rect = NSRect::new(objc2_foundation::NSPoint::new(0.0, 0.0), size);
                let null: *mut AnyObject = std::ptr::null_mut();
                let cg: *mut AnyObject = msg_send![image, CGImageForProposedRect: &mut rect as *mut NSRect, context: null, hints: null];
                let bitmap: *mut AnyObject = if cg.is_null() { std::ptr::null_mut() } else {
                    let b: *mut AnyObject = msg_send![class!(NSBitmapImageRep), alloc];
                    msg_send![b, initWithCGImage: cg]
                };
                let props: *mut AnyObject = msg_send![class!(NSDictionary), dictionary];
                // NSBitmapImageFileTypePNG = 4
                let png: *mut AnyObject = if bitmap.is_null() { std::ptr::null_mut() } else { msg_send![bitmap, representationUsingType: 4usize, properties: props] };
                let out = if png.is_null() {
                    Err("PNG encoding failed".to_string())
                } else {
                    let len: usize = msg_send![png, length];
                    let bytes: *const u8 = msg_send![png, bytes];
                    Ok(std::slice::from_raw_parts(bytes, len).to_vec())
                };
                if !bitmap.is_null() {
                    let _: () = msg_send![bitmap, release];
                }
                let _: () = msg_send![image, release];
                done(out)
            }
        });
        unsafe {
            let cfg: *mut AnyObject = msg_send![class!(WKPDFConfiguration), new];
            let _: () = msg_send![v, createPDFWithConfiguration: cfg, completionHandler: &*block];
            let _: () = msg_send![cfg, release];
        }
    }

    /// The whole page as one long PDF page.
    pub fn page_pdf(wv: &impl PageView, done: impl FnOnce(Result<Vec<u8>, String>) + 'static) {
        use objc2::class;
        let v = ptr(wv);
        let done = std::cell::RefCell::new(Some(done));
        let block = block2::RcBlock::new(move |pdf: *mut AnyObject, _error: *mut AnyObject| {
            let Some(done) = done.borrow_mut().take() else { return };
            if pdf.is_null() {
                return done(Err("the page could not be made into a PDF (is the tab loaded?)".into()));
            }
            unsafe {
                let len: usize = msg_send![pdf, length];
                let bytes: *const u8 = msg_send![pdf, bytes];
                if len == 0 || bytes.is_null() {
                    return done(Err("the page made an empty PDF".into()));
                }
                done(Ok(std::slice::from_raw_parts(bytes, len).to_vec()));
            }
        });
        unsafe {
            let cfg: *mut AnyObject = msg_send![class!(WKPDFConfiguration), new];
            let _: () = msg_send![v, createPDFWithConfiguration: cfg, completionHandler: &*block];
            let _: () = msg_send![cfg, release];
        }
    }

    /// Show alert / confirm / prompt as proper dialogs. WebKit sends them to the UI delegate, and wry's delegate
    /// doesn't answer them, so `alert()` silently vanished and `confirm()` always said Cancel. The methods are added
    /// to wry's delegate class once, after the first webview exists.
    pub fn install_page_dialogs(wv: &WebView) {
        use objc2::runtime::{AnyClass, Bool, Imp, Sel};
        use objc2::sel;
        static ONCE: std::sync::Once = std::sync::Once::new();
        ONCE.call_once(|| unsafe {
            // wry's delegate class (its runtime name isn't fixed, so take it from a live webview).
            let delegate: *mut AnyObject = msg_send![ptr(wv), UIDelegate];
            if delegate.is_null() {
                return;
            }
            let cls = (*delegate).class();
            let cls = cls as *const AnyClass as *mut AnyClass;
            type Done0 = block2::Block<dyn Fn()>;
            type DoneBool = block2::Block<dyn Fn(Bool)>;
            type DoneText = block2::Block<dyn Fn(*mut objc2_foundation::NSString)>;
            unsafe extern "C-unwind" fn alert(_: *mut AnyObject, _: Sel, wv: *mut AnyObject, msg: *mut objc2_foundation::NSString, frame: *mut AnyObject, done: &Done0) {
                if out_of_sight(wv, msg) {
                    return done.call(());
                }
                let done = done.copy();
                page_dialog(wv, msg, frame, None, &["OK"], None, move |_, _| done.call(()));
            }
            unsafe extern "C-unwind" fn confirm(_: *mut AnyObject, _: Sel, wv: *mut AnyObject, msg: *mut objc2_foundation::NSString, frame: *mut AnyObject, done: &DoneBool) {
                if out_of_sight(wv, msg) {
                    return done.call((Bool::new(false),));
                }
                let done = done.copy();
                page_dialog(wv, msg, frame, None, &["OK", "Cancel"], None, move |r, _| done.call((Bool::new(r == 1000),)));
            }
            unsafe extern "C-unwind" fn prompt(
                _: *mut AnyObject,
                _: Sel,
                wv: *mut AnyObject,
                msg: *mut objc2_foundation::NSString,
                default: *mut objc2_foundation::NSString,
                frame: *mut AnyObject,
                done: &DoneText,
            ) {
                if out_of_sight(wv, msg) {
                    return done.call((std::ptr::null_mut(),));
                }
                let d = if default.is_null() { String::new() } else { wry::text(&*default) };
                let done = done.copy();
                page_dialog(wv, msg, frame, None, &["OK", "Cancel"], Some(&d), move |r, text| match text.filter(|_| r == 1000) {
                    Some(t) => done.call((objc2::rc::Retained::autorelease_ptr(objc2_foundation::NSString::from_str(&t)),)),
                    None => done.call((std::ptr::null_mut(),)),
                });
            }
            let add = |name: Sel, imp: Imp, types: &std::ffi::CStr| {
                objc2::ffi::class_addMethod(cls, name, imp, types.as_ptr());
            };
            add(sel!(webView:runJavaScriptAlertPanelWithMessage:initiatedByFrame:completionHandler:), std::mem::transmute::<*const (), Imp>(alert as *const ()), c"v@:@@@@?");
            add(sel!(webView:runJavaScriptConfirmPanelWithMessage:initiatedByFrame:completionHandler:), std::mem::transmute::<*const (), Imp>(confirm as *const ()), c"v@:@@@@?");
            add(
                sel!(webView:runJavaScriptTextInputPanelWithPrompt:defaultText:initiatedByFrame:completionHandler:),
                std::mem::transmute::<*const (), Imp>(prompt as *const ()),
                c"v@:@@@@@?",
            );
            unsafe extern "C-unwind" fn before_unload(_: *mut AnyObject, _: Sel, wv: *mut AnyObject, _msg: *mut objc2_foundation::NSString, frame: *mut AnyObject, done: &DoneBool) {
                let id = wv as usize;
                let hidden: bool = super::out_of_view(wv);
                let freely = LEAVES_FREELY.with_borrow_mut(|l| l.remove(&id)).is_some_and(|t| t.elapsed().as_secs() < 3);
                if let Some(close) = (hidden && !freely).then(|| closing(id, None)).flatten() {
                    done.call((Bool::new(false),));
                    return close(false);
                }
                if hidden || freely || !super::ASK_BEFORE_LEAVING.load(std::sync::atomic::Ordering::Relaxed) {
                    return done.call((Bool::new(true),));
                }
                let done = done.copy();
                let close = closing(id, None);
                let text = objc2_foundation::NSString::from_str("What you changed on it may not be saved.");
                sheet_titled(wv, objc2::rc::Retained::as_ptr(&text).cast_mut(), frame, Some("Leave this page?"), &["Leave", "Stay"], None, move |r, _| {
                    let leaves = r == 1000;
                    done.call((Bool::new(leaves),));
                    if let Some(close) = close.filter(|_| leaves) {
                        close(true);
                    }
                });
            }
            add(sel!(_webView:runBeforeUnloadConfirmPanelWithMessage:initiatedByFrame:completionHandler:), std::mem::transmute::<*const (), Imp>(before_unload as *const ()), c"v@:@@@@?");
            unsafe extern "C-unwind" fn did_close(_: *mut AnyObject, _: Sel, wv: *mut AnyObject) {
                if CLOSING.with_borrow(|c| c.contains_key(&(wv as usize))) {
                    return close_when_heard(wv);
                }
                let window: *mut AnyObject = msg_send![wv, window];
                if window.is_null() {
                    return;
                }
                // Only a pop-up's window closes (a floating one holds the page inset on a pane, not as its content); a tab
                // asking to close must not close Valerie's.
                let content: *mut AnyObject = msg_send![window, contentView];
                let id: *mut objc2_foundation::NSString = msg_send![window, identifier];
                let popup = !id.is_null() && (*id).to_string() == POPUP_ID;
                if content == wv || popup {
                    crate::log::line("page", "a pop-up window closed itself");
                    // Later: closing frees this webview, which WebKit is still calling.
                    let _: () = msg_send![window, performSelector: sel!(close), withObject: std::ptr::null_mut::<AnyObject>(), afterDelay: 0.0f64];
                }
            }
            add(sel!(webViewDidClose:), std::mem::transmute::<*const (), Imp>(did_close as *const ()), c"v@:@");
            // A page's own Print button (window.print()) does nothing in WebKit unless the app prints for it (pages.site_print).
            extern "C" {
                static _dispatch_main_q: std::ffi::c_void;
                fn dispatch_async_f(queue: *const std::ffi::c_void, context: *mut std::ffi::c_void, work: extern "C" fn(*mut std::ffi::c_void));
            }
            extern "C" fn print_later(ctx: *mut std::ffi::c_void) {
                let (wv, frame) = *unsafe { Box::from_raw(ctx as *mut (*mut AnyObject, *mut AnyObject)) };
                unsafe {
                    print_view(wv, frame);
                    let _: () = msg_send![frame, release];
                    let _: () = msg_send![wv, release];
                }
            }
            unsafe extern "C-unwind" fn print_frame(_: *mut AnyObject, _: Sel, wv: *mut AnyObject, frame: *mut AnyObject) {
                if wv.is_null() || !super::SITE_PRINT.load(std::sync::atomic::Ordering::Relaxed) {
                    return;
                }
                crate::log::line("page", "a page asked to print");
                // After this returns: the page waits for the answer, and the print panel needs the page to lay itself out.
                let _: *mut AnyObject = msg_send![wv, retain];
                let _: *mut AnyObject = msg_send![frame, retain];
                dispatch_async_f(&raw const _dispatch_main_q, Box::into_raw(Box::new((wv, frame))) as *mut std::ffi::c_void, print_later);
            }
            add(sel!(_webView:printFrame:), std::mem::transmute::<*const (), Imp>(print_frame as *const ()), c"v@:@@");
        });
    }

    /// A server's certificate trust (SecTrustRef).
    #[repr(C)]
    struct SecTrust {
        _p: [u8; 0],
    }
    unsafe impl objc2::RefEncode for SecTrust {
        const ENCODING_REF: objc2::Encoding = objc2::Encoding::Pointer(&objc2::Encoding::Struct("__SecTrust", &[]));
    }

    thread_local! {
        /// The leaf certificate each host showed last (host → SHA-256 hex), for "Visit anyway". Never saved.
        static SEEN_CERTS: std::cell::RefCell<std::collections::HashMap<String, String>> = Default::default();
        /// Pages showing a certificate error with "Visit anyway": webview → (its address, host, certificate hash).
        static CERT_FAILED: std::cell::RefCell<std::collections::HashMap<usize, (String, String, String)>> = Default::default();
    }

    /// SHA-256 (hex) of the leaf certificate in a server's trust.
    unsafe fn leaf_hash(trust: *const SecTrust) -> Option<String> {
        use sha2::{Digest, Sha256};
        #[link(name = "Security", kind = "framework")]
        extern "C" {
            fn SecTrustCopyCertificateChain(trust: *const SecTrust) -> *mut AnyObject;
            fn SecCertificateCopyData(cert: *mut AnyObject) -> *mut AnyObject;
        }
        if trust.is_null() {
            return None;
        }
        let chain = SecTrustCopyCertificateChain(trust);
        if chain.is_null() {
            return None;
        }
        let n: usize = msg_send![chain, count];
        let mut out = None;
        if n > 0 {
            let leaf: *mut AnyObject = msg_send![chain, objectAtIndex: 0usize];
            let data = SecCertificateCopyData(leaf);
            if !data.is_null() {
                let len: usize = msg_send![data, length];
                let bytes: *const u8 = msg_send![data, bytes];
                if !bytes.is_null() && len > 0 {
                    out = Some(crate::crypt::hex(&Sha256::digest(std::slice::from_raw_parts(bytes, len))));
                }
                let _: () = msg_send![data, release];
            }
        }
        let _: () = msg_send![chain, release];
        out
    }

    /// A server's certificate (pages.visit_anyway): trusted only when the user confirmed this exact certificate for
    /// this host on its error page; otherwise WebKit checks it as always.
    unsafe fn server_trust(space: *mut AnyObject, done: &block2::Block<dyn Fn(isize, *mut AnyObject)>) {
        let null = std::ptr::null_mut::<AnyObject>();
        let trust: *const SecTrust = msg_send![space, serverTrust];
        let host: *mut objc2_foundation::NSString = msg_send![space, host];
        let host = if host.is_null() { String::new() } else { (*host).to_string().to_lowercase() };
        let Some(hash) = leaf_hash(trust) else { return done.call((1, null)) };
        let trusted = super::certificate_trusted(&host, &hash);
        SEEN_CERTS.with(|s| {
            let mut s = s.borrow_mut();
            if s.len() >= 256 {
                s.clear();
            }
            s.insert(host, hash);
        });
        if trusted {
            // 0 = use this credential: the certificate the user chose to trust.
            let cred: *mut AnyObject = msg_send![objc2::class!(NSURLCredential), credentialForTrust: trust];
            return done.call((0, cred));
        }
        done.call((1, null))
    }

    /// Remember that this view shows a certificate error, with the host and certificate "Visit anyway" would trust.
    /// False when there's no certificate to offer.
    unsafe fn note_cert_failure(wv: *mut AnyObject, info: *mut AnyObject, address: &str) -> bool {
        let host = url::Url::parse(address).ok().and_then(|u| u.host_str().map(str::to_lowercase)).unwrap_or_default();
        let trust: *mut AnyObject = if info.is_null() { std::ptr::null_mut() } else { msg_send![info, objectForKey: &*objc2_foundation::NSString::from_str("NSURLErrorFailingURLPeerTrustErrorKey")] };
        let hash = leaf_hash(trust as *const SecTrust).or_else(|| SEEN_CERTS.with(|s| s.borrow().get(&host).cloned())).filter(|_| !host.is_empty());
        CERT_FAILED.with(|f| {
            let mut f = f.borrow_mut();
            if f.len() >= 64 {
                f.clear();
            }
            match &hash {
                Some(h) => f.insert(wv as usize, (address.to_string(), host.clone(), h.clone())),
                None => f.remove(&(wv as usize)),
            };
        });
        if hash.is_none() {
            crate::log::line("page", format!("no certificate to offer \"Visit anyway\" for {host}"));
        }
        hash.is_some()
    }

    /// The certificate error page's "Visit anyway" asked. Only the page this view failed to load, still showing its
    /// error, can ask, and only for its own host and the certificate seen then; the user decides in a sheet whose
    /// default button is Cancel. Yes trusts that certificate for that host until Valerie quits.
    pub fn visit_anyway(wv: &WebView) {
        use objc2_foundation::NSString;
        use std::sync::atomic::Ordering::Relaxed;
        unsafe {
            let v = ptr(wv);
            let url: *mut AnyObject = msg_send![v, URL];
            let s: *mut NSString = if url.is_null() { std::ptr::null_mut() } else { msg_send![url, absoluteString] };
            let address = if s.is_null() { String::new() } else { (*s).to_string() };
            let Some((failed_at, host, hash)) = CERT_FAILED.with(|f| f.borrow().get(&(v as usize)).cloned()) else {
                crate::log::line("page", "ignored \"Visit anyway\" from a page that isn't a certificate error");
                return;
            };
            // A page that really loaded has a trust of its own; the error page has none.
            let trust: *const SecTrust = msg_send![v, serverTrust];
            if !super::VISIT_ANYWAY.load(Relaxed) || failed_at != address || !trust.is_null() {
                crate::log::line("page", format!("ignored \"Visit anyway\" for {host}: its certificate error isn't showing any more"));
                return;
            }
            let window: *mut AnyObject = msg_send![v, window];
            let open: *mut AnyObject = if window.is_null() { std::ptr::null_mut() } else { msg_send![window, attachedSheet] };
            if !open.is_null() {
                return;
            }
            let shown = host.trim_start_matches("www.");
            let body = NSString::from_str(&format!(
                "Valerie couldn't confirm that this is the real {shown}. Anyone between you and it could read or change what you send, passwords included. Go on only if you know why, like a device on your own network.\n\nValerie will trust this certificate for {shown} until it quits."
            ));
            let msg = objc2::rc::Retained::as_ptr(&body) as *mut NSString;
            if out_of_sight(v, msg) {
                return;
            }
            crate::log::line("page", format!("visit anyway: asking whether to trust {host}'s certificate"));
            let _: *mut AnyObject = msg_send![v, retain];
            sheet_titled(v, msg, std::ptr::null_mut(), Some(&format!("Visit {shown} without a private connection?")), &["Cancel", "Visit Anyway"], None, move |code, _| {
                if code == 1001 {
                    super::trust_certificate(&host, &hash);
                    CERT_FAILED.with(|f| f.borrow_mut().remove(&(v as usize)));
                    crate::log::line("page", format!("visit anyway: trusting {host}'s certificate until Valerie quits"));
                    let to: *mut AnyObject = msg_send![objc2::class!(NSURL), URLWithString: &*NSString::from_str(&address)];
                    if !to.is_null() {
                        let req: *mut AnyObject = msg_send![objc2::class!(NSURLRequest), requestWithURL: to];
                        let _: *mut AnyObject = msg_send![v, loadRequest: req];
                    }
                } else {
                    crate::log::line("page", format!("visit anyway: kept {host} closed"));
                }
                let _: () = msg_send![v, release];
            });
        }
    }

    /// The key WebKit seals the keys that sites save (IndexedDB CryptoKeys) with. Left to itself WebKit reads it from
    /// the Keychain on every save and load, so after each update the Mac asked for the login password over and over.
    /// Valerie hands it over instead, read once a run (setting `passwords.webcrypto_key`).
    pub fn install_webcrypto_key(wv: &WebView) {
        use objc2::runtime::{AnyClass, Imp, Sel};
        use objc2::sel;
        type Done = block2::Block<dyn Fn(*mut AnyObject)>;
        unsafe fn ns_key() -> *mut AnyObject {
            match super::webcrypto_key() {
                Some(k) => msg_send![objc2::class!(NSData), dataWithBytes: k.as_ptr() as *const std::ffi::c_void, length: k.len()],
                None => std::ptr::null_mut(),
            }
        }
        unsafe extern "C-unwind" fn key(_: *mut AnyObject, _: Sel, _wv: *mut AnyObject) -> *mut AnyObject {
            ns_key()
        }
        unsafe extern "C-unwind" fn key_later(_: *mut AnyObject, _: Sel, _wv: *mut AnyObject, done: *mut Done) {
            if let Some(done) = done.as_ref() {
                done.call((ns_key(),));
            }
        }
        static ONCE: std::sync::Once = std::sync::Once::new();
        ONCE.call_once(|| unsafe {
            let delegate: *mut AnyObject = msg_send![ptr(wv), navigationDelegate];
            if delegate.is_null() {
                return;
            }
            let cls = (*delegate).class() as *const AnyClass as *mut AnyClass;
            let a = objc2::ffi::class_addMethod(cls, sel!(_webCryptoMasterKeyForWebView:), std::mem::transmute::<*const (), Imp>(key as *const ()), c"@@:@".as_ptr());
            let b = objc2::ffi::class_addMethod(cls, sel!(_webCryptoMasterKeyForWebView:completionHandler:), std::mem::transmute::<*const (), Imp>(key_later as *const ()), c"v@:@@?".as_ptr());
            if !a.as_bool() || !b.as_bool() {
                crate::log::line("webcrypto", "couldn't hand WebKit the site key; the Mac may ask about the WebCrypto Master Key");
            }
        });
    }

    /// WebKit's own Keychain item, as raw bytes (it stores them base64). Asks the Mac, like WebKit did.
    pub fn webkit_keychain_key() -> Option<Vec<u8>> {
        let bundle = unsafe {
            let b: *mut AnyObject = msg_send![objc2::class!(NSBundle), mainBundle];
            let id: *mut objc2_foundation::NSString = msg_send![b, bundleIdentifier];
            if id.is_null() { return None } else { (*id).to_string() }
        };
        let stored = match crate::passwords::keychain::get_by_account(&format!("com.apple.WebKit.WebCrypto.master+{bundle}")) {
            Ok(v) => v?,
            Err(e) => {
                crate::log::line("webcrypto", format!("couldn't read WebKit's key from the Keychain: {e}"));
                return None;
            }
        };
        unsafe {
            let d: *mut AnyObject = msg_send![objc2::class!(NSData), alloc];
            let d: *mut AnyObject = msg_send![d, initWithBase64EncodedString: &*objc2_foundation::NSString::from_str(stored.trim()), options: 0usize];
            if d.is_null() {
                return None;
            }
            let len: usize = msg_send![d, length];
            let bytes: *const u8 = msg_send![d, bytes];
            let v = std::slice::from_raw_parts(bytes, len).to_vec();
            let _: () = msg_send![d, release];
            (!v.is_empty()).then_some(v)
        }
    }

    /// Two things WebKit leaves to the browser, added to wry's navigation delegate class once: a page that says why a
    /// site didn't load (WebKit shows nothing: the tab stays blank, or on the page before), and the name and password
    /// box for sites that sign in over HTTP (without one they only ever answer "401 Unauthorized").
    pub fn install_load_failures(wv: &WebView) {
        use objc2::runtime::{AnyClass, Imp, Sel};
        use objc2::{class, sel};
        use objc2_foundation::{NSPoint, NSRect, NSSize, NSString};
        use std::sync::atomic::Ordering::Relaxed;
        type Done = block2::Block<dyn Fn(isize, *mut AnyObject)>;
        unsafe fn text(s: *mut NSString) -> String {
            if s.is_null() { String::new() } else { (*s).to_string() }
        }
        unsafe extern "C-unwind" fn failed(_: *mut AnyObject, _: Sel, wv: *mut AnyObject, _nav: *mut AnyObject, error: *mut AnyObject) {
            if error.is_null() || !super::ERROR_PAGE.load(Relaxed) {
                return;
            }
            let code: isize = msg_send![error, code];
            let domain = text(msg_send![error, domain]);
            let info: *mut AnyObject = msg_send![error, userInfo];
            let url: *mut AnyObject = if info.is_null() { std::ptr::null_mut() } else { msg_send![info, objectForKey: &*NSString::from_str("NSErrorFailingURLKey")] };
            let address = if url.is_null() { String::new() } else { text(msg_send![url, absoluteString]) };
            // Stopped on purpose (another page asked for, a download, a link another app opens): nothing went wrong.
            // A port that browsers keep shut: WebKit has its own error for it, and would show nothing at all.
            let shut = domain == "WebKitErrorDomain" && code == super::PORT_KEPT_SHUT;
            if (domain != "NSURLErrorDomain" && !shut) || code == -999 || code == -1002 || !(address.starts_with("http://") || address.starts_with("https://")) {
                return;
            }
            let why = text(msg_send![error, localizedDescription]);
            crate::log::line("page", format!("{} didn't load ({code}): {why}", super::host_of(&address)));
            let load = sel!(_loadAlternateHTMLString:baseURL:forUnreachableURL:);
            let can: bool = msg_send![wv, respondsToSelector: load];
            if can {
                // The address stays the one that failed, so reload tries it again and Back goes where it should.
                let mut html = super::error_page_html(&address, code, &why, super::OFFLINE_GAME.load(Relaxed));
                // A certificate that can't be checked (bad date, untrusted, unknown root, not yet valid).
                if (-1204..=-1201).contains(&code) && super::VISIT_ANYWAY.load(Relaxed) && note_cert_failure(wv, info, &address) {
                    html = html.replacen("</main>", &format!("{}</main>", super::visit_anyway_html(&address)), 1);
                }
                let _: () = msg_send![wv, _loadAlternateHTMLString: &*NSString::from_str(&html), baseURL: url, forUnreachableURL: url];
            }
        }
        unsafe extern "C-unwind" fn challenge(_: *mut AnyObject, _: Sel, wv: *mut AnyObject, ch: *mut AnyObject, done: &Done) {
            let null = std::ptr::null_mut::<AnyObject>();
            let space: *mut AnyObject = msg_send![ch, protectionSpace];
            let method = if space.is_null() { String::new() } else { text(msg_send![space, authenticationMethod]) };
            if method == "NSURLAuthenticationMethodServerTrust" && super::VISIT_ANYWAY.load(Relaxed) {
                return server_trust(space, done);
            }
            if method == "NSURLAuthenticationMethodClientCertificate" && super::CLIENT_CERTIFICATES.load(Relaxed) {
                return crate::client_certs::asked(wv, space, done.copy());
            }
            let password = matches!(method.as_str(), "NSURLAuthenticationMethodDefault" | "NSURLAuthenticationMethodHTTPBasic" | "NSURLAuthenticationMethodHTTPDigest" | "NSURLAuthenticationMethodNTLM");
            // 1 = what WebKit does by itself (certificates, a name and password the system already holds).
            if !password || !super::HTTP_SIGN_IN.load(Relaxed) {
                return done.call((1, null));
            }
            let failures: isize = msg_send![ch, previousFailureCount];
            let proposed: *mut AnyObject = msg_send![ch, proposedCredential];
            let saved = failures == 0 && !proposed.is_null() && {
                let has: bool = msg_send![proposed, hasPassword];
                has
            };
            if saved {
                return done.call((1, null));
            }
            let host = text(msg_send![space, host]);
            let secure: bool = msg_send![space, receivesCredentialSecurely];
            let done = done.copy();
            if failures > 0 {
                return show(wv, host, secure, failures, done);
            }
            // A password manager extension (webRequestAuthProvider) may have the name and password: it's asked first.
            let response: *mut AnyObject = msg_send![ch, failureResponse];
            let at: *mut AnyObject = if response.is_null() { response } else { msg_send![response, URL] };
            let url = if at.is_null() { String::new() } else { text(msg_send![at, absoluteString]) };
            let scheme = if method.ends_with("Digest") { "digest" } else if method.ends_with("NTLM") { "ntlm" } else { "basic" };
            let realm: *mut NSString = msg_send![space, realm];
            let ask_ext = crate::ext_more::SignIn { url, host: host.clone(), port: msg_send![space, port], scheme: scheme.into(), realm: if realm.is_null() { String::new() } else { (*realm).to_string() } };
            let _: *mut AnyObject = msg_send![wv, retain];
            crate::ext_more::sign_in(ask_ext, Box::new(move |found| unsafe {
                match found {
                    Some((n, p)) => {
                        crate::log::line("page", format!("{host} asked for a name and password: an extension filled it in"));
                        let (n, p) = (NSString::from_str(&n), NSString::from_str(&p));
                        let cred: *mut AnyObject = msg_send![class!(NSURLCredential), credentialWithUser: &*n, password: &*p, persistence: 1usize];
                        done.call((0, cred));
                    }
                    None => show(wv, host, secure, failures, done),
                }
                let _: () = msg_send![wv, release];
            }));
        }
        /// Valerie's own sign-in box, once the page can be seen.
        unsafe fn show(wv: *mut AnyObject, host: String, secure: bool, failures: isize, done: block2::RcBlock<dyn Fn(isize, *mut AnyObject)>) {
            let hidden: bool = super::out_of_view(wv);
            if !hidden {
                return ask(wv, host, secure, failures, done);
            }
            // A new page stays hidden until it first draws (pages.wait_for_first_draw), and this one can't draw until
            // it's answered: look once more after Valerie has shown it anyway. Still hidden then (an agent's tab, a
            // background tab): nobody can type into it, so it goes on signed out.
            let _: *mut AnyObject = msg_send![wv, retain];
            let held = std::cell::RefCell::new(Some((host, done)));
            let later = block2::RcBlock::new(move |_timer: *mut AnyObject| {
                let Some((host, done)) = held.borrow_mut().take() else { return };
                let hidden: bool = super::out_of_view(wv);
                if hidden {
                    crate::log::line("page", format!("{host} asked for a name and password in a tab out of sight: left signed out"));
                    done.call((0, std::ptr::null_mut()));
                } else {
                    ask(wv, host, secure, failures, done);
                }
                let _: () = msg_send![wv, release];
            });
            let _: *mut AnyObject = msg_send![class!(NSTimer), scheduledTimerWithTimeInterval: 1.3f64, repeats: false, block: &*later];
        }
        unsafe fn ask(wv: *mut AnyObject, host: String, secure: bool, failures: isize, done: block2::RcBlock<dyn Fn(isize, *mut AnyObject)>) {
            crate::log::line("page", format!("{host} asked for a name and password (HTTP sign-in)"));
            if crate::platform::test_windows().as_deref() == Some("unseen") {
                return done.call((0, std::ptr::null_mut()));
            }
            let alert: *mut AnyObject = msg_send![class!(NSAlert), new];
            let _: () = msg_send![alert, setMessageText: &*NSString::from_str(&format!("Sign in to {}", host.trim_start_matches("www.")))];
            let mut note = Vec::new();
            if failures > 0 {
                note.push("That name or password wasn't accepted.");
            }
            if !secure {
                note.push("This connection isn't private: your password is sent without encryption.");
            }
            let _: () = msg_send![alert, setInformativeText: &*NSString::from_str(&note.join(" "))];
            for b in ["Sign In", "Cancel"] {
                let _: *mut AnyObject = msg_send![alert, addButtonWithTitle: &*NSString::from_str(b)];
            }
            let field = |cls: &AnyClass, y: f64, hint: &str| -> *mut AnyObject {
                let f: *mut AnyObject = msg_send![cls, alloc];
                let f: *mut AnyObject = msg_send![f, initWithFrame: NSRect::new(NSPoint::new(0.0, y), NSSize::new(280.0, 24.0))];
                let _: () = msg_send![f, setPlaceholderString: &*NSString::from_str(hint)];
                f
            };
            let (name, pass) = (field(class!(NSTextField), 30.0, "Name"), field(class!(NSSecureTextField), 0.0, "Password"));
            let boxed: *mut AnyObject = msg_send![class!(NSView), alloc];
            let boxed: *mut AnyObject = msg_send![boxed, initWithFrame: NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(280.0, 54.0))];
            let _: () = msg_send![boxed, addSubview: name];
            let _: () = msg_send![boxed, addSubview: pass];
            let _: () = msg_send![name, setNextKeyView: pass];
            let _: () = msg_send![alert, setAccessoryView: boxed];
            let sheet: *mut AnyObject = msg_send![alert, window];
            let _: () = msg_send![sheet, setInitialFirstResponder: name];
            let finish = move |code: isize| {
                if code == 1000 {
                    let (n, p): (*mut NSString, *mut NSString) = (msg_send![name, stringValue], msg_send![pass, stringValue]);
                    // 1 = kept until Valerie quits, never written to disk.
                    let cred: *mut AnyObject = msg_send![class!(NSURLCredential), credentialWithUser: n, password: p, persistence: 1usize];
                    done.call((0, cred));
                } else {
                    // 0 with nothing = go on without signing in: the site's own "401" page shows.
                    done.call((0, std::ptr::null_mut()));
                }
                for v in [name, pass, boxed, alert] {
                    let _: () = msg_send![v, release];
                }
            };
            let window: *mut AnyObject = msg_send![wv, window];
            if window.is_null() {
                let code: isize = msg_send![alert, runModal];
                finish(code);
            } else {
                let block = block2::RcBlock::new(move |code: isize| finish(code));
                let _: () = msg_send![alert, beginSheetModalForWindow: window, completionHandler: &*block];
            }
        }
        static ONCE: std::sync::Once = std::sync::Once::new();
        ONCE.call_once(|| unsafe {
            let delegate: *mut AnyObject = msg_send![ptr(wv), navigationDelegate];
            if delegate.is_null() {
                return;
            }
            let cls = (*delegate).class() as *const AnyClass as *mut AnyClass;
            let a = objc2::ffi::class_addMethod(cls, sel!(webView:didFailProvisionalNavigation:withError:), std::mem::transmute::<*const (), Imp>(failed as *const ()), c"v@:@@@".as_ptr());
            let b = objc2::ffi::class_addMethod(cls, sel!(webView:didReceiveAuthenticationChallenge:completionHandler:), std::mem::transmute::<*const (), Imp>(challenge as *const ()), c"v@:@@@?".as_ptr());
            if !a.as_bool() || !b.as_bool() {
                crate::log::line("page", "couldn't add the error page or the sign-in box to the page delegate");
            }
        });
    }

    /// Only the webview the mouse is actually over sets the cursor. AppKit sends mouse moves to every view whose area
    /// holds the mouse, covered or not, so the sidebar's full-window view under a page kept setting the arrow while
    /// the page set the text cursor, and the cursor flickered between them. A covered view gets one more move (so
    /// its hover effects end), then none until the mouse is back over it. Added to wry's webview class once.
    pub fn cursor_from_top_view_only(wv: &WebView) {
        use objc2::runtime::{AnyClass, Imp, Sel};
        use objc2::sel;
        use std::{cell::RefCell, collections::HashSet};
        static ONCE: std::sync::Once = std::sync::Once::new();
        thread_local! { static COVERED: RefCell<HashSet<usize>> = RefCell::new(HashSet::new()); }
        unsafe extern "C-unwind" fn mouse_moved(this: *mut AnyObject, _: Sel, event: *mut AnyObject) {
            let covered = || -> bool {
                let window: *mut AnyObject = msg_send![this, window];
                let content: *mut AnyObject = if window.is_null() { std::ptr::null_mut() } else { msg_send![window, contentView] };
                if content.is_null() {
                    return false;
                }
                let frame: *mut AnyObject = msg_send![content, superview];
                let at: objc2_foundation::NSPoint = msg_send![event, locationInWindow];
                let at: objc2_foundation::NSPoint = if frame.is_null() { at } else { msg_send![frame, convertPoint: at, fromView: std::ptr::null_mut::<AnyObject>()] };
                let hit: *mut AnyObject = msg_send![content, hitTest: at];
                !hit.is_null() && !msg_send![hit, isDescendantOf: this]
            };
            let first = COVERED.with(|c| {
                let mut c = c.borrow_mut();
                if covered() {
                    c.insert(this as usize)
                } else {
                    c.remove(&(this as usize));
                    true
                }
            });
            if first {
                if let Some(sup) = AnyClass::get(c"WKWebView") {
                    let _: () = msg_send![super(&*this, sup), mouseMoved: event];
                }
            }
        }
        ONCE.call_once(|| unsafe {
            let cls = AnyClass::get(c"WryWebView").unwrap_or_else(|| (*ptr(wv)).class());
            let added = objc2::ffi::class_addMethod(
                cls as *const AnyClass as *mut AnyClass,
                sel!(mouseMoved:),
                std::mem::transmute::<*const (), Imp>(mouse_moved as *const ()),
                c"v@:@".as_ptr(),
            );
            if !added.as_bool() {
                crate::log::line("cursor", "couldn't add mouseMoved: to the webview class; the cursor may flicker over pages");
            }
        });
    }

    /// The floating video's return button. WebKit asks the UI delegate before the video comes back, on screen or not;
    /// a hidden tab can't be relied on to report it, and only the button itself calls this.
    pub fn on_video_return(wv: &WebView, f: Box<dyn Fn(usize) + Send + Sync>) {
        use objc2::runtime::{AnyClass, Imp, Sel};
        use objc2::sel;
        static RETURN: std::sync::OnceLock<Box<dyn Fn(usize) + Send + Sync>> = std::sync::OnceLock::new();
        unsafe extern "C-unwind" fn may_return(_: *mut AnyObject, _: Sel, wv: *mut AnyObject) {
            if let Some(f) = RETURN.get() {
                f(wv as usize);
            }
        }
        if RETURN.set(f).is_err() {
            return;
        }
        unsafe {
            let delegate: *mut AnyObject = msg_send![ptr(wv), UIDelegate];
            if delegate.is_null() {
                return;
            }
            let cls = (*delegate).class() as *const AnyClass as *mut AnyClass;
            objc2::ffi::class_addMethod(cls, sel!(_webViewFullscreenMayReturnToInline:), std::mem::transmute::<*const (), Imp>(may_return as *const ()), c"v@:@".as_ptr());
        }
    }

    /// WebKit moves a page into its own window for full screen. `f` hears which page is about to go (true) and which is
    /// back in Valerie's window (false).
    pub fn on_page_fullscreen(wv: &WebView, f: Box<dyn Fn(usize, bool) + Send + Sync>) {
        use objc2::runtime::{AnyClass, Imp, Sel};
        use objc2::sel;
        static BACK: std::sync::OnceLock<Box<dyn Fn(usize, bool) + Send + Sync>> = std::sync::OnceLock::new();
        // WebKit has just moved the page and nothing animates yet: rounded corners would stay on the video.
        unsafe extern "C-unwind" fn will_enter(_: *mut AnyObject, _: Sel, wv: *mut AnyObject) {
            crate::log::line("fullscreen", "page entering full screen");
            let layer: *mut AnyObject = msg_send![wv, layer];
            if !layer.is_null() {
                let _: () = msg_send![layer, setCornerRadius: 0.0f64];
                let _: () = msg_send![layer, setMasksToBounds: false];
            }
            if let Some(f) = BACK.get() {
                f(wv as usize, true);
            }
        }
        unsafe extern "C-unwind" fn did_exit(_: *mut AnyObject, _: Sel, wv: *mut AnyObject) {
            crate::log::line("fullscreen", "page back in the window");
            crate::quick_fullscreen::finish();
            if let Some(f) = BACK.get() {
                f(wv as usize, false);
            }
        }
        if BACK.set(f).is_err() {
            return;
        }
        crate::quick_fullscreen::install();
        unsafe {
            let view_class = (*ptr(wv)).class() as *const AnyClass as *mut AnyClass;
            objc2::ffi::class_addMethod(view_class, sel!(convertRect:toView:), std::mem::transmute::<*const (), Imp>(convert_rect as *const ()), c"{CGRect={CGPoint=dd}{CGSize=dd}}@:{CGRect={CGPoint=dd}{CGSize=dd}}@".as_ptr());
            let delegate: *mut AnyObject = msg_send![ptr(wv), UIDelegate];
            if delegate.is_null() {
                return;
            }
            let cls = (*delegate).class() as *const AnyClass as *mut AnyClass;
            let add = |name: Sel, imp: Imp| objc2::ffi::class_addMethod(cls, name, imp, c"v@:@".as_ptr());
            add(sel!(_webViewWillEnterFullscreen:), std::mem::transmute::<*const (), Imp>(will_enter as *const ()));
            add(sel!(_webViewDidExitFullscreen:), std::mem::transmute::<*const (), Imp>(did_exit as *const ()));
        }
    }

    /// WebKit photographs the page before full screen by converting the view's frame as if it were in the view's own
    /// coordinates, which is off by the page's position: beside a sidebar the picture came out shifted, half of it blank.
    unsafe extern "C-unwind" fn convert_rect(this: *mut AnyObject, sel: objc2::runtime::Sel, rect: objc2_foundation::NSRect, to: *mut AnyObject) -> objc2_foundation::NSRect {
        use objc2::class;
        use objc2_foundation::NSRect;
        let frame: NSRect = msg_send![this, frame];
        let is_own_frame = to.is_null() && rect.origin == frame.origin && rect.size == frame.size;
        let rect = if is_own_frame { msg_send![this, bounds] } else { rect };
        let inherited = class!(NSView).instance_method(sel).expect("NSView converts rects").implementation();
        let inherited: unsafe extern "C-unwind" fn(*mut AnyObject, objc2::runtime::Sel, NSRect, *mut AnyObject) -> NSRect = std::mem::transmute(inherited);
        inherited(this, sel, rect, to)
    }

    /// Every page reports its own full screen changes to the delegate `on_page_fullscreen` set up.
    pub fn watch_page_fullscreen(wv: &WebView) {
        use objc2::sel;
        unsafe {
            let v = ptr(wv);
            let delegate: *mut AnyObject = msg_send![v, UIDelegate];
            let can: bool = msg_send![v, respondsToSelector: sel!(_setFullscreenDelegate:)];
            if can && !delegate.is_null() {
                let _: () = msg_send![v, _setFullscreenDelegate: delegate];
            }
            // Otherwise WebKit keeps a title bar's height free at the top of the page until the animation ends, then the video jumps.
            if msg_send![v, respondsToSelector: sel!(_setAutomaticallyAdjustsContentInsets:)] {
                let _: () = msg_send![v, _setAutomaticallyAdjustsContentInsets: false];
            }
        }
    }

    /// True while WebKit holds this page in its full screen window, where Valerie's layout means nothing.
    pub fn in_page_fullscreen(wv: &WebView) -> bool {
        use objc2::sel;
        unsafe {
            let v = ptr(wv);
            let can: bool = msg_send![v, respondsToSelector: sel!(fullscreenState)];
            if !can {
                return false;
            }
            let state: isize = msg_send![v, fullscreenState];
            state != 0
        }
    }

    /// Ends the page's full screen, as Escape does. `stuck`: the page itself has left already and only WebKit's window
    /// hasn't, so WebKit's own exit would wait for the page for ever.
    /// (closeAllMediaPresentations leaves the page behind in a hidden window, and its tab blank.)
    pub fn leave_page_fullscreen(wv: &WebView, stuck: bool) {
        use objc2::sel;
        unsafe {
            let window: *mut AnyObject = msg_send![ptr(wv), window];
            if window.is_null() {
                return;
            }
            let controller: *mut AnyObject = msg_send![window, windowController];
            if stuck && !controller.is_null() && msg_send![controller, respondsToSelector: sel!(exitFullScreenImmediately)] {
                let _: () = msg_send![controller, exitFullScreenImmediately];
            } else {
                let _: () = msg_send![window, cancelOperation: std::ptr::null_mut::<AnyObject>()];
            }
        }
    }

    /// In WebKit's full screen window although it isn't in full screen (any more).
    pub fn stranded_in_fullscreen(wv: &WebView) -> bool {
        use objc2::runtime::AnyClass;
        let window: *mut AnyObject = unsafe { msg_send![ptr(wv), window] };
        let Some(class) = AnyClass::get(c"WebCoreFullScreenWindow") else { return false };
        !window.is_null() && unsafe { msg_send![window, isKindOfClass: class] } && !in_page_fullscreen(wv)
    }

    /// Whether the mouse is somewhere else than in this window.
    pub fn mouse_outside(window: &tao::window::Window) -> bool {
        use objc2_foundation::{NSPoint, NSRect};
        use tao::platform::macos::WindowExtMacOS;
        let (frame, at): (NSRect, NSPoint) = unsafe { (msg_send![window.ns_window() as *mut AnyObject, frame], msg_send![objc2::class!(NSEvent), mouseLocation]) };
        at.x < frame.origin.x || at.x > frame.origin.x + frame.size.width || at.y < frame.origin.y || at.y > frame.origin.y + frame.size.height
    }

    pub fn webview_id(wv: &WebView) -> usize {
        ptr(wv) as usize
    }

    pub fn is_webview(wv: &WebView, id: usize) -> bool {
        ptr(wv) as usize == id
    }

    /// Marks the windows `popup_window` makes, so `window.close()` from their page closes them.
    const POPUP_ID: &str = "valerie.popup";

    /// A site's pop-up at the size it asked for ("Sign in with Google"). Wry's own pop-ups have no UI delegate, so
    /// `window.close()` did nothing and they stayed open after signing in; this one shares its opener's delegate.
    /// `floating` gives it Valerie's look: no title bar, the page inset on a frosted pane, and the window buttons in a
    /// strip that slides open while the pointer is at the top edge (dragging that strip moves the window).
    pub fn popup_window<T: objc2::Message>(opener: &impl objc2::Message, configuration: &impl objc2::Message, size: (f64, f64), position: Option<(f64, f64)>, floating: bool) -> Option<objc2::rc::Retained<T>> {
        use objc2::class;
        use objc2_app_kit::{NSBackingStoreType, NSWindowStyleMask};
        use objc2_foundation::{NSPoint, NSRect, NSSize};
        unsafe {
            let opener = opener as *const _ as *mut AnyObject;
            let configuration = configuration as *const _ as *mut AnyObject;
            let parent: *mut AnyObject = msg_send![opener, window];
            if parent.is_null() {
                return None;
            }
            let screen: *mut AnyObject = msg_send![parent, screen];
            if screen.is_null() {
                return None;
            }
            let parent_frame: NSRect = msg_send![parent, frame];
            let screen_frame: NSRect = msg_send![screen, frame];
            let mut origin = match position {
                Some((x, y)) => NSPoint::new(x, screen_frame.size.height - y - size.1),
                None => parent_frame.origin,
            };
            let mut test_spot = None;
            if super::test_windows().is_some() {
                let screens: *mut AnyObject = msg_send![class!(NSScreen), screens];
                let count: usize = msg_send![screens, count];
                if count > 1 {
                    let spare: *mut AnyObject = msg_send![screens, objectAtIndex: 1usize];
                    let frame: NSRect = msg_send![spare, frame];
                    origin = NSPoint::new(frame.origin.x + 40.0, frame.origin.y + frame.size.height - size.1 - 80.0);
                    test_spot = Some(origin);
                }
            }
            let rect = NSRect::new(origin, NSSize::new(size.0, size.1));
            let mut style = NSWindowStyleMask::Titled | NSWindowStyleMask::Closable | NSWindowStyleMask::Miniaturizable | NSWindowStyleMask::Resizable;
            if floating {
                style |= NSWindowStyleMask::FullSizeContentView;
            }
            let window: *mut AnyObject = msg_send![class!(NSWindow), alloc];
            let window: *mut AnyObject = msg_send![window, initWithContentRect: rect, styleMask: style, backing: NSBackingStoreType::Buffered, defer: false];
            let webview: *mut AnyObject = msg_send![class!(WKWebView), alloc];
            let webview: *mut AnyObject = msg_send![webview, initWithFrame: rect, configuration: configuration];
            let delegate: *mut AnyObject = msg_send![opener, UIDelegate];
            let _: () = msg_send![webview, setUIDelegate: delegate];
            // The window frees itself, and with it the webview, when it closes.
            let _: () = msg_send![window, setReleasedWhenClosed: true];
            let _: () = msg_send![window, setIdentifier: &*objc2_foundation::NSString::from_str(POPUP_ID)];
            if floating {
                float_popup(window, webview, size);
            } else {
                let _: () = msg_send![window, setContentView: webview];
            }
            see_through(window);
            let _: () = msg_send![window, makeKeyAndOrderFront: std::ptr::null_mut::<AnyObject>()];
            // Showing can move it to the display in use.
            if let Some(spot) = test_spot {
                let _: () = msg_send![window, setFrameOrigin: spot];
            }
            objc2::rc::Retained::from_raw(webview.cast())
        }
    }

    /// VALERIE_TEST_WINDOWS=unseen: the window is there and its pages draw, but nothing shows and the mouse goes through it.
    pub fn see_through(window: *mut AnyObject) {
        if super::test_windows().as_deref() == Some("unseen") {
            let _: () = unsafe { msg_send![window, setAlphaValue: 0.0f64] };
            let _: () = unsafe { msg_send![window, setIgnoresMouseEvents: true] };
        }
    }

    /// Dresses a pop-up window as a floating pane (see `popup_window`). The hover watcher goes away with the window.
    unsafe fn float_popup(window: *mut AnyObject, webview: *mut AnyObject, size: (f64, f64)) {
        use objc2::class;
        use objc2_foundation::{NSPoint, NSRect, NSSize, NSString};
        use std::{cell::Cell, rc::Rc};
        const BEZEL: f64 = 6.0;
        const STRIP: f64 = 28.0; // the title bar's height, so the buttons sit centred in it
        let _: () = msg_send![window, setTitlebarAppearsTransparent: true];
        let _: () = msg_send![window, setTitleVisibility: 1isize]; // hidden
        let pane: *mut AnyObject = msg_send![class!(NSVisualEffectView), alloc];
        let pane: *mut AnyObject = msg_send![pane, initWithFrame: NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(size.0, size.1))];
        let _: () = msg_send![pane, setMaterial: 7isize]; // sidebar
        let _: () = msg_send![pane, setBlendingMode: 0isize]; // behind the window
        let _: () = msg_send![pane, setState: 1isize]; // always active
        let _: () = msg_send![window, setContentView: pane];
        let _: () = msg_send![pane, release];
        let page_frame = |open: bool, (w, h): (f64, f64)| {
            let top = if open { STRIP } else { BEZEL };
            NSRect::new(NSPoint::new(BEZEL, BEZEL), NSSize::new((w - 2.0 * BEZEL).max(0.0), (h - BEZEL - top).max(0.0)))
        };
        let _: () = msg_send![webview, setFrame: page_frame(false, size)];
        let _: () = msg_send![webview, setAutoresizingMask: 18usize]; // width and height follow the window
        let _: () = msg_send![webview, setWantsLayer: true];
        let layer: *mut AnyObject = msg_send![webview, layer];
        if !layer.is_null() {
            let _: () = msg_send![layer, setCornerRadius: 10.0f64];
            let _: () = msg_send![layer, setMasksToBounds: true];
        }
        let _: () = msg_send![pane, addSubview: webview];
        let set_buttons = move |hidden: bool| {
            for b in 0usize..3 {
                let btn: *mut AnyObject = msg_send![window, standardWindowButton: b];
                if !btn.is_null() {
                    let _: () = msg_send![btn, setHidden: hidden];
                }
            }
        };
        set_buttons(true);
        // Mouse moves and exits over the whole window, even while it isn't the key window.
        let area: *mut AnyObject = msg_send![class!(NSTrackingArea), alloc];
        let area: *mut AnyObject = msg_send![area, initWithRect: NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(0.0, 0.0)), options: (0x01usize | 0x02 | 0x80 | 0x200), owner: pane, userInfo: std::ptr::null_mut::<AnyObject>()];
        let _: () = msg_send![pane, addTrackingArea: area];
        let _: () = msg_send![area, release];
        let open = Rc::new(Cell::new(false));
        let watch = block2::RcBlock::new(move |event: *mut AnyObject| -> *mut AnyObject {
            let frame: NSRect = msg_send![window, frame];
            let at: NSPoint = msg_send![class!(NSEvent), mouseLocation];
            let inside = at.x >= frame.origin.x && at.x <= frame.origin.x + frame.size.width && at.y >= frame.origin.y && at.y <= frame.origin.y + frame.size.height;
            let from_top = frame.origin.y + frame.size.height - at.y;
            // A little past the bezel opens the strip; once open, the whole strip keeps it open.
            let want = inside && from_top <= if open.get() { STRIP } else { BEZEL + 6.0 };
            if want != open.get() {
                open.set(want);
                set_buttons(!want);
                let content: *mut AnyObject = msg_send![window, contentView];
                let bounds: NSRect = msg_send![content, bounds];
                let to = page_frame(want, (bounds.size.width, bounds.size.height));
                let animator: *mut AnyObject = msg_send![webview, animator];
                let _: () = msg_send![animator, setFrame: to];
            }
            event
        });
        // Mouse moved, left-dragged, entered and exited.
        let mask: u64 = (1 << 5) | (1 << 6) | (1 << 8) | (1 << 9);
        let monitor: *mut AnyObject = msg_send![class!(NSEvent), addLocalMonitorForEventsMatchingMask: mask, handler: &*watch];
        let center: *mut AnyObject = msg_send![class!(NSNotificationCenter), defaultCenter];
        let token = Rc::new(Cell::new(std::ptr::null_mut::<AnyObject>()));
        let token2 = token.clone();
        let closing = block2::RcBlock::new(move |_note: *mut AnyObject| {
            let _: () = msg_send![class!(NSEvent), removeMonitor: monitor];
            let center: *mut AnyObject = msg_send![class!(NSNotificationCenter), defaultCenter];
            let t = token2.replace(std::ptr::null_mut());
            if !t.is_null() {
                let _: () = msg_send![center, removeObserver: t];
            }
        });
        let name = NSString::from_str("NSWindowWillCloseNotification");
        let t: *mut AnyObject = msg_send![center, addObserverForName: &*name, object: window, queue: std::ptr::null_mut::<AnyObject>(), usingBlock: &*closing];
        token.set(t);
    }

    /// Nobody can answer a dialog from a tab they can't see (an agent's hidden tab, a page being read, a background
    /// tab), and the page freezes until someone does: it gets "Cancel".
    /// A page's dialogs in a row (pages.stop_repeated_dialogs).
    #[derive(Clone, Copy)]
    struct Asking {
        last: std::time::Instant,
        count: u32,
        /// You had enough of them.
        silent: bool,
    }

    thread_local! {
        static ASKING: std::cell::RefCell<std::collections::HashMap<usize, Asking>> = std::cell::RefCell::default();
    }

    /// Notes another dialog of a page: (whether to offer the way out, whether you already took it).
    pub(super) fn asks_again(page: usize) -> (bool, bool) {
        if !super::STOP_REPEATED_DIALOGS.load(std::sync::atomic::Ordering::Relaxed) {
            return (false, false);
        }
        ASKING.with_borrow_mut(|all| {
            all.retain(|_, a| a.last.elapsed().as_secs() < 10);
            let a = all.entry(page).and_modify(|a| a.count += 1).or_insert(Asking { last: std::time::Instant::now(), count: 1, silent: false });
            a.last = std::time::Instant::now();
            (a.count > 2, a.silent)
        })
    }

    pub(super) fn silence_dialogs(page: usize) {
        ASKING.with_borrow_mut(|all| {
            if let Some(a) = all.get_mut(&page) {
                a.silent = true;
            }
        });
    }

    /// Runs `f` on the main thread in a second. A page that asks in a loop waits that long for each answer, so it can't
    /// keep Valerie busy.
    fn in_a_second(f: impl FnOnce() + 'static) {
        later(1000, f)
    }

    /// Runs `f` on the main thread, asked from any thread.
    pub fn on_main(f: impl FnOnce() + Send + 'static) {
        later(0, f)
    }

    /// Runs `f` on the main thread, where it was asked, after `ms` milliseconds.
    pub fn later(ms: i64, f: impl FnOnce() + 'static) {
        extern "C" {
            static _dispatch_main_q: std::ffi::c_void;
            fn dispatch_time(when: u64, delta: i64) -> u64;
            fn dispatch_after_f(when: u64, queue: *const std::ffi::c_void, context: *mut std::ffi::c_void, work: extern "C" fn(*mut std::ffi::c_void));
        }
        extern "C" fn run(ctx: *mut std::ffi::c_void) {
            let f = unsafe { Box::from_raw(ctx as *mut Box<dyn FnOnce()>) };
            f();
        }
        let f: Box<Box<dyn FnOnce()>> = Box::new(Box::new(f));
        unsafe { dispatch_after_f(dispatch_time(0, ms * 1_000_000), &raw const _dispatch_main_q, Box::into_raw(f) as *mut std::ffi::c_void, run) }
    }

    /// A page's own dialog. From the third in a row on it has a button that ends them until the page has been quiet for
    /// ten seconds; the rest get the last of `buttons` (Cancel, or an alert's OK).
    unsafe fn page_dialog(
        webview: *mut AnyObject,
        msg: *mut objc2_foundation::NSString,
        frame: *mut AnyObject,
        title: Option<&str>,
        buttons: &[&str],
        input: Option<&str>,
        reply: impl FnOnce(isize, Option<String>) + 'static,
    ) {
        let page = webview as usize;
        let (offer, silent) = asks_again(page);
        let no = 999 + buttons.len() as isize;
        if silent {
            return in_a_second(move || reply(no, None));
        }
        let mut all = buttons.to_vec();
        if offer {
            all.push("Stop These Messages");
        }
        sheet_titled(webview, msg, frame, title, &all, input, move |r, text| {
            if r > no {
                crate::log::line("page", "you stopped a page's messages");
                silence_dialogs(page);
                return reply(no, None);
            }
            // The time you took to read it doesn't count as quiet.
            ASKING.with_borrow_mut(|all| if let Some(a) = all.get_mut(&page) { a.last = std::time::Instant::now() });
            reply(r, text)
        });
    }

    unsafe fn out_of_sight(webview: *mut AnyObject, msg: *mut objc2_foundation::NSString) -> bool {
        let hidden: bool = super::out_of_view(webview);
        if hidden {
            let text = if msg.is_null() { String::new() } else { wry::text(&*msg) };
            crate::log::line("page", format!("dismissed a dialog from a tab out of sight: {}", text.chars().take(120).collect::<String>()));
        }
        hidden
    }

    /// An NSAlert sheet on the page's window, titled with the page's site (a sheet doesn't freeze the rest of
    /// Valerie the way a modal alert would). `reply` gets the button (1000 = first) and any typed text.
    unsafe fn sheet(
        webview: *mut AnyObject,
        msg: *mut objc2_foundation::NSString,
        frame: *mut AnyObject,
        buttons: &[&str],
        input: Option<&str>,
        reply: impl FnOnce(isize, Option<String>) + 'static,
    ) {
        sheet_titled(webview, msg, frame, None, buttons, input, reply);
    }

    unsafe fn sheet_titled(
        webview: *mut AnyObject,
        msg: *mut objc2_foundation::NSString,
        frame: *mut AnyObject,
        heading: Option<&str>,
        buttons: &[&str],
        input: Option<&str>,
        reply: impl FnOnce(isize, Option<String>) + 'static,
    ) -> Option<objc2::rc::Retained<AnyObject>> {
        use objc2::class;
        use objc2_foundation::{NSPoint, NSRect, NSSize, NSString};
        let host: Option<String> = (|| {
            let origin: *mut AnyObject = if frame.is_null() { std::ptr::null_mut() } else { msg_send![frame, securityOrigin] };
            let h: *mut NSString = if origin.is_null() { std::ptr::null_mut() } else { msg_send![origin, host] };
            (!h.is_null()).then(|| (*h).to_string()).filter(|s| !s.is_empty())
        })();
        // A test copy that nobody sees (scripts/test-copy.sh) doesn't put a question on the screen of whoever uses this Mac.
        if super::test_windows().as_deref() == Some("unseen") {
            // VALERIE_TEST_YES: the questions a test says yes to, with | between them.
            let yes = heading.is_some_and(|h| std::env::var("VALERIE_TEST_YES").is_ok_and(|y| y.split('|').any(|y| !y.is_empty() && h.starts_with(y))));
            let answer = if yes { 0 } else { buttons.len().max(1) - 1 };
            crate::log::line("page", format!("a question in an unseen test copy got “{}”: {}", buttons.get(answer).unwrap_or(&""), heading.unwrap_or("a page's dialog")));
            reply(1000 + answer as isize, None);
            return None;
        }
        let alert: *mut AnyObject = msg_send![class!(NSAlert), new];
        let title = heading.map(str::to_string).unwrap_or_else(|| host.map_or("This page says".to_string(), |h| format!("{} says", h.trim_start_matches("www."))));
        let _: () = msg_send![alert, setMessageText: &*NSString::from_str(&title)];
        let body = if msg.is_null() { String::new() } else { wry::text(&*msg) };
        let _: () = msg_send![alert, setInformativeText: &*NSString::from_str(&body)];
        for b in buttons {
            let _: *mut AnyObject = msg_send![alert, addButtonWithTitle: &*NSString::from_str(b)];
        }
        let field: *mut AnyObject = match input {
            Some(d) => {
                let f: *mut AnyObject = msg_send![class!(NSTextField), alloc];
                let f: *mut AnyObject = msg_send![f, initWithFrame: NSRect::new(NSPoint::new(0.0, 0.0), NSSize::new(280.0, 24.0))];
                let _: () = msg_send![f, setStringValue: &*NSString::from_str(d)];
                let _: () = msg_send![alert, setAccessoryView: f];
                let win: *mut AnyObject = msg_send![alert, window];
                let _: () = msg_send![win, setInitialFirstResponder: f];
                f
            }
            None => std::ptr::null_mut(),
        };
        let reply = std::cell::RefCell::new(Some(reply));
        super::QUESTIONS_OPEN.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let finish = move |code: isize| {
            super::QUESTIONS_OPEN.fetch_sub(1, std::sync::atomic::Ordering::Relaxed);
            let text = (!field.is_null()).then(|| {
                let s: *mut NSString = msg_send![field, stringValue];
                if s.is_null() { String::new() } else { (*s).to_string() }
            });
            if let Some(r) = reply.borrow_mut().take() {
                r(code, text);
            }
            let _: () = msg_send![alert, release];
        };
        let window: *mut AnyObject = if webview.is_null() { std::ptr::null_mut() } else { msg_send![webview, window] };
        if window.is_null() {
            let code: isize = msg_send![alert, runModal];
            finish(code);
            None
        } else {
            let shown = objc2::rc::Retained::retain(alert);
            // Not from here: the event loop's lock is held while Valerie handles an event, and a window that redraws while the
            // sheet slides in waits for that lock forever.
            let window = objc2::rc::Retained::retain(window).expect("a window");
            later(0, move || {
                let block = block2::RcBlock::new(move |code: isize| finish(code));
                let _: () = msg_send![alert, beginSheetModalForWindow: &*window, completionHandler: &*block];
            });
            shown
        }
    }

    /// `sheet_titled` for a page that Chromium shows. `reply` gets the button's place, from 0, and any typed text.
    pub fn page_sheet(view: *mut AnyObject, title: &str, body: &str, buttons: &[&str], input: Option<&str>, reply: impl FnOnce(usize, Option<String>) + 'static) {
        let msg = objc2_foundation::NSString::from_str(body);
        let m = objc2::rc::Retained::as_ptr(&msg) as *mut objc2_foundation::NSString;
        unsafe { sheet_titled(view, m, std::ptr::null_mut(), Some(title), buttons, input, move |r, text| reply((r - 1000).max(0) as usize, text)); }
    }

    /// A page's own dialog under a title that's known already (pages in Chromium). The last button stands for "no".
    pub fn page_says(view: *mut AnyObject, title: &str, text: &str, buttons: &[&str], input: Option<&str>, reply: impl FnOnce(usize, Option<String>) + 'static) {
        if view.is_null() {
            return page_sheet(view, title, text, buttons, input, reply);
        }
        let msg = objc2_foundation::NSString::from_str(text);
        let m = objc2::rc::Retained::as_ptr(&msg) as *mut objc2_foundation::NSString;
        unsafe {
            if out_of_sight(view, m) {
                return reply(buttons.len() - 1, None);
            }
            page_dialog(view, m, std::ptr::null_mut(), Some(title), buttons, input, move |r, text| reply((r - 1000).max(0) as usize, text))
        }
    }

    /// Whether a page is left without a question: it's out of sight, an agent sends it on, or pages.ask_before_leaving is off.
    pub fn leaves_at_once(view: *mut AnyObject) -> bool {
        let freely = LEAVES_FREELY.with_borrow_mut(|l| l.remove(&(view as usize))).is_some_and(|t| t.elapsed().as_secs() < 3);
        let hidden: bool = !view.is_null() && out_of_view(view);
        freely || hidden || !super::ASK_BEFORE_LEAVING.load(std::sync::atomic::Ordering::Relaxed)
    }

    /// The sheet with the code to scan for a passkey (passkeys_ui.rs). Dropping it closes it.
    pub struct PasskeyPanel {
        alert: objc2::rc::Retained<AnyObject>,
        picture: objc2::rc::Retained<AnyObject>,
        words: objc2::rc::Retained<AnyObject>,
        open: std::rc::Rc<std::cell::Cell<bool>>,
    }

    /// `done` gets the place of the button pressed, from 0.
    pub fn passkey_panel(wv: &impl PageView, title: &str, body: &str, buttons: &[&str], done: impl FnOnce(usize) + 'static) -> PasskeyPanel {
        use objc2::{class, rc::Retained};
        use objc2_foundation::{NSPoint, NSRect, NSSize, NSString};
        const W: f64 = 400.0;
        const CODE: f64 = 220.0;
        const WORDS: f64 = 50.0;
        // NSTextAlignmentCenter has another number on Intel.
        const CENTER: isize = if cfg!(target_arch = "x86_64") { 2 } else { 1 };
        let at = |x: f64, y: f64, w: f64, h: f64| NSRect::new(NSPoint::new(x, y), NSSize::new(w, h));
        unsafe {
            let made = |class: &objc2::runtime::AnyClass, frame: NSRect| {
                let v: *mut AnyObject = msg_send![class, alloc];
                let v: *mut AnyObject = msg_send![v, initWithFrame: frame];
                Retained::from_raw(v).expect("a view")
            };
            let alert: *mut AnyObject = msg_send![class!(NSAlert), new];
            let alert = Retained::from_raw(alert).expect("an alert");
            let _: () = msg_send![&*alert, setMessageText: &*NSString::from_str(title)];
            let _: () = msg_send![&*alert, setInformativeText: &*NSString::from_str(body)];
            for b in buttons {
                let _: *mut AnyObject = msg_send![&*alert, addButtonWithTitle: &*NSString::from_str(b)];
            }
            let all = made(class!(NSView), at(0.0, 0.0, W, CODE + WORDS));
            let picture = made(class!(NSImageView), at((W - CODE) / 2.0, WORDS, CODE, CODE));
            let _: () = msg_send![&*picture, setWantsLayer: true];
            let layer: *mut AnyObject = msg_send![&*picture, layer];
            let _: () = msg_send![layer, setCornerRadius: 12.0f64];
            let _: () = msg_send![layer, setMasksToBounds: true];
            let tint: *mut AnyObject = msg_send![class!(NSColor), secondaryLabelColor];
            let _: () = msg_send![&*picture, setContentTintColor: tint];
            let words: *mut AnyObject = msg_send![class!(NSTextField), wrappingLabelWithString: &*NSString::from_str("")];
            let words = Retained::retain(words).expect("a label");
            let _: () = msg_send![&*words, setFrame: at(0.0, 0.0, W, WORDS - 10.0)];
            let _: () = msg_send![&*words, setAlignment: CENTER];
            let _: () = msg_send![&*words, setSelectable: false];
            let _: () = msg_send![&*all, addSubview: &*picture];
            let _: () = msg_send![&*all, addSubview: &*words];
            let _: () = msg_send![&*alert, setAccessoryView: &*all];
            let window: *mut AnyObject = msg_send![ptr(wv), window];
            // A test copy that nobody sees doesn't put it on the screen of whoever uses this Mac.
            let window = if super::test_windows().as_deref() == Some("unseen") { std::ptr::null_mut() } else { window };
            let panel = PasskeyPanel { alert, picture, words, open: std::rc::Rc::new(std::cell::Cell::new(!window.is_null())) };
            panel.show(None, "Getting ready…");
            if !window.is_null() {
                let (open, done) = (panel.open.clone(), std::cell::RefCell::new(Some(done)));
                let block = block2::RcBlock::new(move |code: isize| {
                    if let Some(done) = done.borrow_mut().take().filter(|_| open.replace(false)) {
                        done((code - 1000).max(0) as usize);
                    }
                });
                let _: () = msg_send![&*panel.alert, beginSheetModalForWindow: window, completionHandler: &*block];
            }
            panel
        }
    }

    impl PasskeyPanel {
        /// The code (a picture file's bytes), or a phone when there's none to scan, and what to do.
        pub fn show(&self, code: Option<&[u8]>, words: &str) {
            use objc2::class;
            use objc2_foundation::{NSData, NSString};
            unsafe {
                let image: *mut AnyObject = match code {
                    Some(b) => {
                        let i: *mut AnyObject = msg_send![class!(NSImage), alloc];
                        let i: *mut AnyObject = msg_send![i, initWithData: &*NSData::with_bytes(b)];
                        msg_send![i, autorelease]
                    }
                    None => {
                        let i: *mut AnyObject = msg_send![class!(NSImage), imageWithSystemSymbolName: &*NSString::from_str("iphone.radiowaves.left.and.right"), accessibilityDescription: std::ptr::null_mut::<AnyObject>()];
                        let size: *mut AnyObject = msg_send![class!(NSImageSymbolConfiguration), configurationWithPointSize: 64.0f64, weight: 0.0f64];
                        msg_send![i, imageWithSymbolConfiguration: size]
                    }
                };
                let _: () = msg_send![&*self.picture, setImage: image];
                let label = if code.is_some() { "QR code for your phone's camera" } else { "Phone" };
                let _: () = msg_send![&*self.picture, setAccessibilityLabel: &*NSString::from_str(label)];
                let _: () = msg_send![&*self.words, setStringValue: &*NSString::from_str(words)];
            }
        }
    }

    impl Drop for PasskeyPanel {
        fn drop(&mut self) {
            if !self.open.replace(false) {
                return;
            }
            unsafe {
                let sheet: *mut AnyObject = msg_send![&*self.alert, window];
                let parent: *mut AnyObject = msg_send![sheet, sheetParent];
                if !parent.is_null() {
                    let _: () = msg_send![parent, endSheet: sheet, returnCode: -1isize];
                }
            }
        }
    }

    pub fn print(wv: &WebView) {
        unsafe { print_view(ptr(wv), std::ptr::null_mut()) }
    }

    /// The print panel for a webview, or for one frame of it (`frame`, a `_WKFrameHandle`: a page printing an iframe).
    unsafe fn print_view(v: *mut AnyObject, frame: *mut AnyObject) {
        use objc2::class;
        unsafe {
            let info: *mut AnyObject = msg_send![class!(NSPrintInfo), sharedPrintInfo];
            let one_frame = !frame.is_null() && { let can: bool = msg_send![v, respondsToSelector: objc2::sel!(_printOperationWithPrintInfo:forFrame:)]; can };
            let op: *mut AnyObject = if one_frame { msg_send![v, _printOperationWithPrintInfo: info, forFrame: frame] } else { msg_send![v, printOperationWithPrintInfo: info] };
            let win: *mut AnyObject = msg_send![v, window];
            if op.is_null() || win.is_null() {
                return;
            }
            // WebKit's print operation needs a frame to lay the page out into.
            let view: *mut AnyObject = msg_send![op, view];
            let bounds: objc2_foundation::NSRect = msg_send![v, bounds];
            let _: () = msg_send![view, setFrame: bounds];
            let _: () = msg_send![op, runOperationModalForWindow: win, delegate: std::ptr::null_mut::<AnyObject>(), didRunSelector: None::<objc2::runtime::Sel>, contextInfo: std::ptr::null_mut::<std::ffi::c_void>()];
        }
    }

    // ---------------------------------------------------------------- location (CoreLocation.framework)

    #[link(name = "CoreLocation", kind = "framework")]
    extern "C" {}

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct Coordinate {
        latitude: f64,
        longitude: f64,
    }

    unsafe impl objc2::Encode for Coordinate {
        const ENCODING: objc2::Encoding = objc2::Encoding::Struct("CLLocationCoordinate2D", &[objc2::Encoding::Double, objc2::Encoding::Double]);
    }

    thread_local! {
        static LOCATOR: std::cell::Cell<*mut AnyObject> = const { std::cell::Cell::new(std::ptr::null_mut()) };
        static LOCATED: std::cell::RefCell<Option<Box<dyn FnOnce(serde_json::Value)>>> = const { std::cell::RefCell::new(None) };
        static LOOKING: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
    }

    fn located(answer: serde_json::Value) {
        LOOKING.set(false);
        if let Some(done) = LOCATED.with(|d| d.borrow_mut().take()) {
            done(answer);
        }
    }

    fn location_error(code: i64, message: &str) -> serde_json::Value {
        serde_json::json!({ "error": code, "message": message })
    }

    /// Carry on with what the system allows now: look, keep waiting for its question to be answered, or say no.
    unsafe fn locate_if_allowed(manager: *mut AnyObject) {
        if LOOKING.get() || LOCATED.with(|d| d.borrow().is_none()) {
            return;
        }
        let status: i32 = msg_send![manager, authorizationStatus];
        match status {
            0 => {
                let _: () = msg_send![manager, requestWhenInUseAuthorization];
            }
            3 | 4 => {
                LOOKING.set(true);
                let _: () = msg_send![manager, requestLocation];
            }
            _ => {
                crate::log::line("location", "the system doesn't allow Valerie to use location");
                located(location_error(1, "Location is turned off for Valerie"));
            }
        }
    }

    /// Where the computer is, once; the system asks the user the first time. Call on the main thread, one at a time.
    pub fn locate(done: Box<dyn FnOnce(serde_json::Value)>) {
        use objc2::runtime::{AnyClass, Imp, Sel};
        use objc2::{class, sel};
        if !bundled() {
            return done(location_error(2, "Location needs Valerie to run as an app"));
        }
        unsafe extern "C-unwind" fn changed(_: *mut AnyObject, _: Sel, manager: *mut AnyObject) {
            locate_if_allowed(manager);
        }
        unsafe extern "C-unwind" fn updated(_: *mut AnyObject, _: Sel, _: *mut AnyObject, places: *mut AnyObject) {
            let place: *mut AnyObject = msg_send![places, lastObject];
            if place.is_null() {
                return located(location_error(2, "The computer couldn't find its location"));
            }
            let at: Coordinate = msg_send![place, coordinate];
            let accuracy: f64 = msg_send![place, horizontalAccuracy];
            let altitude: f64 = msg_send![place, altitude];
            let altitude_accuracy: f64 = msg_send![place, verticalAccuracy];
            let heading: f64 = msg_send![place, course];
            let speed: f64 = msg_send![place, speed];
            let time: *mut AnyObject = msg_send![place, timestamp];
            let seconds: f64 = msg_send![time, timeIntervalSince1970];
            // Negative means the computer doesn't know, which pages read as null.
            let known = |v: f64| (v >= 0.0).then_some(v);
            located(serde_json::json!({
                "latitude": at.latitude, "longitude": at.longitude, "accuracy": accuracy,
                "altitude": known(altitude_accuracy).map(|_| altitude), "altitudeAccuracy": known(altitude_accuracy),
                "heading": known(heading), "speed": known(speed), "timestamp": (seconds * 1000.0).round(),
            }));
        }
        unsafe extern "C-unwind" fn failed(_: *mut AnyObject, _: Sel, _: *mut AnyObject, error: *mut AnyObject) {
            let code: isize = msg_send![error, code];
            let text: *mut objc2_foundation::NSString = msg_send![error, localizedDescription];
            let text = if text.is_null() { String::new() } else { (*text).to_string() };
            crate::log::line("location", format!("the computer couldn't find its location: {text}"));
            // kCLErrorDenied is 1.
            located(if code == 1 { location_error(1, "Location is turned off for Valerie") } else { location_error(2, "The computer couldn't find its location") });
        }
        LOCATED.with(|d| *d.borrow_mut() = Some(done));
        unsafe {
            let mut manager = LOCATOR.get();
            if manager.is_null() {
                let name = c"ValerieLocationDelegate";
                let cls: *const AnyClass = match AnyClass::get(name) {
                    Some(c) => c,
                    None => {
                        let c = objc2::ffi::objc_allocateClassPair(class!(NSObject), name.as_ptr(), 0);
                        if c.is_null() {
                            return located(location_error(2, "The computer couldn't find its location"));
                        }
                        let add = |s: Sel, f: *const (), types: &std::ffi::CStr| {
                            objc2::ffi::class_addMethod(c, s, std::mem::transmute::<*const (), Imp>(f), types.as_ptr());
                        };
                        add(sel!(locationManagerDidChangeAuthorization:), changed as *const (), c"v@:@");
                        add(sel!(locationManager:didUpdateLocations:), updated as *const (), c"v@:@@");
                        add(sel!(locationManager:didFailWithError:), failed as *const (), c"v@:@@");
                        objc2::ffi::objc_registerClassPair(c);
                        c
                    }
                };
                // The manager holds its delegate weakly; both live for the app's life.
                let delegate: *mut AnyObject = msg_send![cls, new];
                manager = msg_send![class!(CLLocationManager), new];
                let _: () = msg_send![manager, setDelegate: delegate];
                let _: () = msg_send![manager, setDesiredAccuracy: 100.0f64];
                LOCATOR.set(manager);
            }
            locate_if_allowed(manager);
        }
    }

    // ---------------------------------------------------------------- notifications (UserNotifications.framework)

    #[link(name = "UserNotifications", kind = "framework")]
    extern "C" {}

    static CLICKED: std::sync::OnceLock<Box<dyn Fn(String) + Send + Sync>> = std::sync::OnceLock::new();
    static READY: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

    /// Only an app bundle (with a bundle id) may use the notification center; a bare binary would crash in it.
    fn bundled() -> bool {
        use objc2::class;
        unsafe {
            let b: *mut AnyObject = msg_send![class!(NSBundle), mainBundle];
            let id: *mut objc2_foundation::NSString = msg_send![b, bundleIdentifier];
            !id.is_null()
        }
    }

    pub fn notifications_init(on_click: Box<dyn Fn(String) + Send + Sync>) {
        use objc2::runtime::{AnyClass, Bool, Imp, Sel};
        use objc2::{class, sel};
        let _ = CLICKED.set(on_click);
        if !bundled() {
            return;
        }
        type Done0 = block2::Block<dyn Fn()>;
        type DoneOpts = block2::Block<dyn Fn(usize)>;
        // Clicked: hand the notification's action back to Valerie.
        unsafe extern "C-unwind" fn did_receive(_: *mut AnyObject, _: Sel, _: *mut AnyObject, response: *mut AnyObject, done: &Done0) {
            let note: *mut AnyObject = msg_send![response, notification];
            let req: *mut AnyObject = msg_send![note, request];
            let content: *mut AnyObject = msg_send![req, content];
            let info: *mut AnyObject = msg_send![content, userInfo];
            let key = objc2_foundation::NSString::from_str("action");
            let v: *mut objc2_foundation::NSString = if info.is_null() { std::ptr::null_mut() } else { msg_send![info, objectForKey: &*key] };
            if !v.is_null() {
                if let Some(f) = CLICKED.get() {
                    f((*v).to_string());
                }
            }
            done.call(());
        }
        // Show banners even while Valerie is the front app (macOS hides them by default).
        unsafe extern "C-unwind" fn will_present(_: *mut AnyObject, _: Sel, _: *mut AnyObject, _: *mut AnyObject, done: &DoneOpts) {
            done.call((0b11010,)); // banner | list | sound
        }
        unsafe {
            let name = c"ValerieNotificationDelegate";
            let cls: *const AnyClass = match AnyClass::get(name) {
                Some(c) => c,
                None => {
                    let c = objc2::ffi::objc_allocateClassPair(class!(NSObject), name.as_ptr(), 0);
                    if c.is_null() {
                        return;
                    }
                    let add = |s: Sel, f: *const (), types: &std::ffi::CStr| {
                        objc2::ffi::class_addMethod(c, s, std::mem::transmute::<*const (), Imp>(f), types.as_ptr());
                    };
                    add(sel!(userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:), did_receive as *const (), c"v@:@@@?");
                    add(sel!(userNotificationCenter:willPresentNotification:withCompletionHandler:), will_present as *const (), c"v@:@@@?");
                    objc2::ffi::objc_registerClassPair(c);
                    c
                }
            };
            let center: *mut AnyObject = msg_send![class!(UNUserNotificationCenter), currentNotificationCenter];
            let delegate: *mut AnyObject = msg_send![cls, new]; // the center holds it weakly, so it lives for the app's life
            let _: () = msg_send![center, setDelegate: delegate];
            let asked = block2::RcBlock::new(|granted: Bool, err: *mut AnyObject| {
                READY.store(granted.as_bool(), std::sync::atomic::Ordering::Relaxed);
                if !granted.as_bool() {
                    let why: *mut objc2_foundation::NSString = if err.is_null() { std::ptr::null_mut() } else { msg_send![err, localizedDescription] };
                    let why = if why.is_null() { "turned off in System Settings > Notifications".to_string() } else { (*why).to_string() };
                    crate::log::line("notifications", format!("notifications aren't allowed ({why}); using the fallback"));
                }
            });
            // alert | sound
            let _: () = msg_send![center, requestAuthorizationWithOptions: 6usize, completionHandler: &*asked];
        }
    }

    /// The older notification API, for when macOS refuses the current one (it can remember a refusal for an app's ID
    /// for good). It still shows as Valerie, with its icon; the AppleScript fallback shows Script Editor's.
    pub fn notify_legacy(n: &super::Note) -> bool {
        use objc2::class;
        use objc2::runtime::{AnyClass, Bool, Imp, Sel};
        use objc2::sel;
        use objc2_foundation::NSString;
        if !bundled() || AnyClass::get(c"NSUserNotificationCenter").is_none() {
            return false;
        }
        // Clicked: hand the notification's action back to Valerie. Shown even while Valerie is in front.
        unsafe extern "C-unwind" fn activated(_: *mut AnyObject, _: Sel, _: *mut AnyObject, note: *mut AnyObject) {
            let info: *mut AnyObject = msg_send![note, userInfo];
            let key = objc2_foundation::NSString::from_str("action");
            let v: *mut objc2_foundation::NSString = if info.is_null() { std::ptr::null_mut() } else { msg_send![info, objectForKey: &*key] };
            if !v.is_null() {
                if let Some(f) = CLICKED.get() {
                    f((*v).to_string());
                }
            }
        }
        unsafe extern "C-unwind" fn present(_: *mut AnyObject, _: Sel, _: *mut AnyObject, _: *mut AnyObject) -> Bool {
            Bool::YES
        }
        unsafe {
            let center: *mut AnyObject = msg_send![class!(NSUserNotificationCenter), defaultUserNotificationCenter];
            if center.is_null() {
                return false;
            }
            let has_delegate: *mut AnyObject = msg_send![center, delegate];
            if has_delegate.is_null() {
                let name = c"ValerieLegacyNotificationDelegate";
                let cls: Option<&AnyClass> = AnyClass::get(name).or_else(|| {
                    let c = objc2::ffi::objc_allocateClassPair(class!(NSObject), name.as_ptr(), 0);
                    if c.is_null() {
                        return None;
                    }
                    let add = |s: Sel, f: *const (), types: &std::ffi::CStr| {
                        objc2::ffi::class_addMethod(c, s, std::mem::transmute::<*const (), Imp>(f), types.as_ptr());
                    };
                    add(sel!(userNotificationCenter:didActivateNotification:), activated as *const (), c"v@:@@");
                    add(sel!(userNotificationCenter:shouldPresentNotification:), present as *const (), c"c@:@@");
                    objc2::ffi::objc_registerClassPair(c);
                    AnyClass::get(name)
                });
                if let Some(cls) = cls {
                    let delegate: *mut AnyObject = msg_send![cls, new]; // held weakly by the center: lives for the app's life
                    let _: () = msg_send![center, setDelegate: delegate];
                }
            }
            let note: *mut AnyObject = msg_send![class!(NSUserNotification), new];
            let _: () = msg_send![note, setTitle: &*NSString::from_str(n.title)];
            if !n.subtitle.is_empty() {
                let _: () = msg_send![note, setSubtitle: &*NSString::from_str(n.subtitle)];
            }
            let _: () = msg_send![note, setInformativeText: &*NSString::from_str(n.body)];
            if n.sound {
                let _: () = msg_send![note, setSoundName: &*NSString::from_str("DefaultSoundName")];
            }
            if let Some(a) = &n.action {
                let (k, v) = (NSString::from_str("action"), NSString::from_str(a));
                let info: *mut AnyObject = msg_send![class!(NSDictionary), dictionaryWithObject: &*v, forKey: &*k];
                let _: () = msg_send![note, setUserInfo: info];
            }
            let _: () = msg_send![center, deliverNotification: note];
            let _: () = msg_send![note, release];
        }
        true
    }

    /// Post through the notification center; false when that isn't available (not an app, or not allowed).
    pub fn notify_native(n: &super::Note) -> bool {
        use objc2::class;
        use objc2_foundation::NSString;
        if !bundled() || !READY.load(std::sync::atomic::Ordering::Relaxed) {
            return false;
        }
        unsafe {
            let content: *mut AnyObject = msg_send![class!(UNMutableNotificationContent), new];
            let _: () = msg_send![content, setTitle: &*NSString::from_str(n.title)];
            if !n.subtitle.is_empty() {
                let _: () = msg_send![content, setSubtitle: &*NSString::from_str(n.subtitle)];
            }
            let _: () = msg_send![content, setBody: &*NSString::from_str(n.body)];
            if n.sound {
                let s: *mut AnyObject = msg_send![class!(UNNotificationSound), defaultSound];
                let _: () = msg_send![content, setSound: s];
            }
            if let Some(a) = &n.action {
                let (k, v) = (NSString::from_str("action"), NSString::from_str(a));
                let info: *mut AnyObject = msg_send![class!(NSDictionary), dictionaryWithObject: &*v, forKey: &*k];
                let _: () = msg_send![content, setUserInfo: info];
            }
            let id = NSString::from_str(&crate::mcp::random_hex());
            let req: *mut AnyObject = msg_send![class!(UNNotificationRequest), requestWithIdentifier: &*id, content: content, trigger: std::ptr::null_mut::<AnyObject>()];
            let center: *mut AnyObject = msg_send![class!(UNUserNotificationCenter), currentNotificationCenter];
            let _: () = msg_send![center, addNotificationRequest: req, withCompletionHandler: std::ptr::null::<block2::Block<dyn Fn(*mut AnyObject)>>()];
            let _: () = msg_send![content, release];
        }
        true
    }

    /// A yes/no question as a sheet on the webview's window; `done(true)` for the first button.
    pub fn ask(wv: &WebView, title: &str, body: &str, yes: &str, no: &str, done: impl FnOnce(bool) + 'static) {
        let msg = objc2_foundation::NSString::from_str(body);
        unsafe {
            let m = objc2::rc::Retained::as_ptr(&msg) as *mut objc2_foundation::NSString;
            sheet_titled(ptr(wv), m, std::ptr::null_mut(), Some(title), &[yes, no], None, move |r, _| done(r == 1000));
        }
    }

    /// A question with several answers, as a sheet; `done` gets the index of the button (the first is the default).
    pub fn choose(wv: &WebView, title: &str, body: &str, buttons: &[&str], done: impl FnOnce(usize) + 'static) {
        let msg = objc2_foundation::NSString::from_str(body);
        unsafe {
            let m = objc2::rc::Retained::as_ptr(&msg) as *mut objc2_foundation::NSString;
            sheet_titled(ptr(wv), m, std::ptr::null_mut(), Some(title), buttons, None, move |r, _| done((r - 1000).max(0) as usize));
        }
    }

    thread_local! {
        /// Questions that something else may answer first (`choose_as`), by name.
        static QUESTIONS: std::cell::RefCell<std::collections::HashMap<String, objc2::rc::Retained<AnyObject>>> = std::cell::RefCell::default();
    }

    /// `choose`, for a question that `close_question` can take away again.
    pub fn choose_as(name: &str, wv: &WebView, title: &str, body: &str, buttons: &[&str], done: impl FnOnce(usize) + 'static) {
        let msg = objc2_foundation::NSString::from_str(body);
        let key = name.to_string();
        let shown = unsafe {
            let m = objc2::rc::Retained::as_ptr(&msg) as *mut objc2_foundation::NSString;
            sheet_titled(ptr(wv), m, std::ptr::null_mut(), Some(title), buttons, None, move |r, _| {
                QUESTIONS.with_borrow_mut(|q| q.remove(&key));
                done((r - 1000).max(0) as usize);
            })
        };
        if let Some(alert) = shown {
            QUESTIONS.with_borrow_mut(|q| q.insert(name.to_string(), alert));
        }
    }

    /// Take a question of `choose_as` off the window: it was answered somewhere else.
    pub fn close_question(name: &str) {
        let Some(alert) = QUESTIONS.with_borrow_mut(|q| q.remove(name)) else { return };
        // After the sheet's own `later`, so it's there to close.
        later(0, move || unsafe {
            let sheet: *mut AnyObject = msg_send![&*alert, window];
            let parent: *mut AnyObject = msg_send![sheet, sheetParent];
            if !parent.is_null() {
                let _: () = msg_send![parent, endSheet: sheet];
            }
        });
    }

    /// A folder window (NSOpenPanel); the chosen folder, or None if cancelled.
    pub fn pick_folder(message: &str) -> Option<std::path::PathBuf> {
        use objc2::class;
        unsafe {
            let panel: *mut AnyObject = msg_send![class!(NSOpenPanel), openPanel];
            if panel.is_null() {
                return None;
            }
            let _: () = msg_send![panel, setCanChooseDirectories: true];
            let _: () = msg_send![panel, setCanChooseFiles: false];
            let _: () = msg_send![panel, setAllowsMultipleSelection: false];
            let _: () = msg_send![panel, setCanCreateDirectories: true];
            let m = objc2_foundation::NSString::from_str(message);
            let _: () = msg_send![panel, setMessage: &*m];
            let r: isize = msg_send![panel, runModal];
            if r != 1 {
                return None;
            }
            let url: *mut AnyObject = msg_send![panel, URL];
            if url.is_null() {
                return None;
            }
            let path: *mut objc2_foundation::NSString = msg_send![url, path];
            path.as_ref().map(|p| std::path::PathBuf::from(p.to_string()))
        }
    }

    /// The share menu (NSSharingServicePicker) for a page's address, pointing at the top right of the page.
    pub fn share(wv: &WebView, url: &str) {
        use objc2::class;
        unsafe {
            let v = ptr(wv);
            let s = objc2_foundation::NSString::from_str(url);
            let nsurl: *mut AnyObject = msg_send![class!(NSURL), URLWithString: &*s];
            if nsurl.is_null() {
                return;
            }
            let items: *mut AnyObject = msg_send![class!(NSArray), arrayWithObject: nsurl];
            let picker: *mut AnyObject = msg_send![class!(NSSharingServicePicker), alloc];
            let picker: *mut AnyObject = msg_send![picker, initWithItems: items];
            if picker.is_null() {
                return;
            }
            let b: objc2_foundation::NSRect = msg_send![v, bounds];
            let flipped: bool = msg_send![v, isFlipped];
            // Just under the top edge, near the right; the menu opens downward.
            let x = (b.size.width - 80.0).max(0.0);
            let (y, edge) = if flipped { (6.0, 3usize) } else { (b.size.height - 6.0, 1usize) };
            let at = objc2_foundation::NSRect::new(objc2_foundation::NSPoint::new(x, y), objc2_foundation::NSSize::new(1.0, 1.0));
            let _: () = msg_send![picker, showRelativeToRect: at, ofView: v, preferredEdge: edge];
        }
    }

    /// A file window (NSOpenPanel) for opening files; the chosen files, empty if cancelled.
    pub fn pick_files(message: &str) -> Vec<std::path::PathBuf> {
        use objc2::class;
        unsafe {
            let panel: *mut AnyObject = msg_send![class!(NSOpenPanel), openPanel];
            if panel.is_null() {
                return Vec::new();
            }
            let _: () = msg_send![panel, setCanChooseDirectories: false];
            let _: () = msg_send![panel, setCanChooseFiles: true];
            let _: () = msg_send![panel, setAllowsMultipleSelection: true];
            let m = objc2_foundation::NSString::from_str(message);
            let _: () = msg_send![panel, setMessage: &*m];
            let r: isize = msg_send![panel, runModal];
            if r != 1 {
                return Vec::new();
            }
            let urls: *mut AnyObject = msg_send![panel, URLs];
            if urls.is_null() {
                return Vec::new();
            }
            let n: usize = msg_send![urls, count];
            (0..n)
                .filter_map(|i| {
                    let url: *mut AnyObject = msg_send![urls, objectAtIndex: i];
                    let path: *mut objc2_foundation::NSString = msg_send![url, path];
                    path.as_ref().map(|p| std::path::PathBuf::from(p.to_string()))
                })
                .collect()
        }
    }

    pub fn has_entitlement(name: &str) -> bool {
        use std::ffi::{c_char, c_void, CString};
        #[link(name = "Security", kind = "framework")]
        extern "C" {
            fn SecTaskCreateFromSelf(allocator: *const c_void) -> *const c_void;
            fn SecTaskCopyValueForEntitlement(task: *const c_void, entitlement: *const c_void, error: *mut *const c_void) -> *const c_void;
        }
        #[link(name = "CoreFoundation", kind = "framework")]
        extern "C" {
            fn CFStringCreateWithCString(alloc: *const c_void, s: *const c_char, encoding: u32) -> *const c_void;
            fn CFRelease(cf: *const c_void);
            static kCFBooleanTrue: *const c_void;
        }
        let Ok(name) = CString::new(name) else { return false };
        unsafe {
            let task = SecTaskCreateFromSelf(std::ptr::null());
            if task.is_null() {
                return false;
            }
            let key = CFStringCreateWithCString(std::ptr::null(), name.as_ptr(), 0x0800_0100);
            let value = SecTaskCopyValueForEntitlement(task, key, std::ptr::null_mut());
            let yes = !value.is_null() && value == kCFBooleanTrue;
            if !value.is_null() {
                CFRelease(value);
            }
            CFRelease(key);
            CFRelease(task);
            yes
        }
    }

    pub fn merge_bare_logins(marker: &std::path::Path, profiles: &[String]) {
        use objc2::class;
        use objc2_foundation::NSString;
        // A test instance has its own marker but shares the real app's login stores: it must never write to them.
        if marker.exists() || !bundled() || crate::update::is_test_instance() {
            return;
        }
        let Some(lib) = dirs::home_dir().map(|h| h.join("Library/WebKit")) else { return };
        let (old, new) = (lib.join("valerie/WebsiteDataStore"), lib.join("dev.valerie.browser/WebsiteDataStore"));
        if !old.is_dir() {
            let _ = std::fs::write(marker, "nothing to bring over\n");
            return;
        }
        // The bare binary must not be running, or its files may be half-written.
        // (Matched on each process's program path, not its arguments.)
        let bare_running = crate::platform::command("ps").args(["-Ao", "comm="]).output().is_ok_and(|o| {
            String::from_utf8_lossy(&o.stdout).lines().any(|l| l.trim_end().ends_with("/target/release/valerie") || l.trim_end().ends_with("/target/debug/valerie"))
        });
        if bare_running {
            return;
        }
        let mut report = String::new();
        // Only the profiles in the user's settings.
        let wanted: Vec<[u8; 16]> = profiles.iter().map(|p| super::profile_id(p)).collect();
        for entry in std::fs::read_dir(&old).into_iter().flatten().flatten() {
            let name = entry.file_name().to_string_lossy().to_string();
            let Ok(uuid) = uuid_bytes(&name) else { continue };
            if !wanted.contains(&uuid) {
                continue;
            }
            let dest = new.join(&name);
            if !dest.exists() {
                let ok = crate::platform::command("ditto").arg(entry.path()).arg(&dest).status().is_ok_and(|s| s.success());
                report.push_str(&format!("{name}: copied ({})\n", if ok { "ok" } else { "failed" }));
                continue;
            }
            let cookies = super::read_binary_cookies(&std::fs::read(entry.path().join("Cookies/Cookies.binarycookies")).unwrap_or_default());
            let now = crate::state::now() as f64;
            let cookies: Vec<super::Cookie> = cookies.into_iter().filter(|c| c.expires > now).collect();
            report.push_str(&format!("{name}: merging {} cookies\n", cookies.len()));
            if cookies.is_empty() {
                continue;
            }
            unsafe {
                let id: *mut AnyObject = msg_send![class!(NSUUID), alloc];
                let id: *mut AnyObject = msg_send![id, initWithUUIDBytes: uuid.as_ptr()];
                let store: *mut AnyObject = msg_send![class!(WKWebsiteDataStore), dataStoreForIdentifier: id];
                if store.is_null() {
                    continue;
                }
                let _: *mut AnyObject = msg_send![store, retain]; // lives until the async merge is done (once per launch)
                let jar: *mut AnyObject = msg_send![store, httpCookieStore];
                let pending = std::cell::RefCell::new(Some(cookies));
                let merge = block2::RcBlock::new(move |existing: *mut AnyObject| {
                    let Some(cookies) = pending.borrow_mut().take() else { return };
                    let mut have: std::collections::HashMap<(String, String, String), f64> = Default::default();
                    let n: usize = if existing.is_null() { 0 } else { msg_send![existing, count] };
                    let s = |o: *mut AnyObject, sel: &str| -> String {
                        let v: *mut NSString = match sel {
                            "domain" => msg_send![o, domain],
                            "name" => msg_send![o, name],
                            _ => msg_send![o, path],
                        };
                        if v.is_null() { String::new() } else { (*v).to_string() }
                    };
                    for i in 0..n {
                        let c: *mut AnyObject = msg_send![existing, objectAtIndex: i];
                        let date: *mut AnyObject = msg_send![c, expiresDate];
                        let exp: f64 = if date.is_null() { f64::MAX } else { msg_send![date, timeIntervalSince1970] };
                        have.insert((s(c, "domain"), s(c, "name"), s(c, "path")), exp);
                    }
                    for c in cookies {
                        if have.get(&(c.domain.clone(), c.name.clone(), c.path.clone())).is_some_and(|e| *e >= c.expires) {
                            continue;
                        }
                        let cookie = ns_cookie(&c);
                        if !cookie.is_null() {
                            let _: () = msg_send![jar, setCookie: cookie, completionHandler: std::ptr::null::<block2::Block<dyn Fn()>>()];
                        }
                    }
                });
                let _: () = msg_send![jar, getAllCookies: &*merge];
            }
        }
        let _ = std::fs::write(marker, report);
    }

    /// An autoreleased NSHTTPCookie (null if Foundation rejects it).
    unsafe fn ns_cookie(c: &super::Cookie) -> *mut AnyObject {
        use objc2::class;
        use objc2_foundation::NSString;
        let props: *mut AnyObject = msg_send![class!(NSMutableDictionary), new];
        let put = |k: &str, v: *mut AnyObject| {
            let _: () = msg_send![props, setObject: v, forKey: &*NSString::from_str(k)];
        };
        let st = |v: &str| objc2::rc::Retained::autorelease_ptr(NSString::from_str(v)) as *mut AnyObject;
        put("Domain", st(&c.domain));
        put("Name", st(&c.name));
        put("Path", st(if c.path.is_empty() { "/" } else { &c.path }));
        put("Value", st(&c.value));
        if c.expires > 0.0 {
            let date: *mut AnyObject = msg_send![class!(NSDate), dateWithTimeIntervalSince1970: c.expires];
            put("Expires", date);
        }
        if c.secure {
            put("Secure", st("TRUE"));
        }
        if c.http_only {
            put("HttpOnly", st("TRUE"));
        }
        if matches!(c.same_site.as_str(), "strict" | "lax") {
            put("SameSite", st(&c.same_site));
        }
        let cookie: *mut AnyObject = msg_send![class!(NSHTTPCookie), cookieWithProperties: props];
        let _: () = msg_send![props, release];
        cookie
    }

    /// Put cookies into the web view's own cookie jar (its profile's), then call `done` with how many were set.
    pub fn set_cookies(wv: &WebView, cookies: Vec<super::Cookie>, done: impl FnOnce(usize) + 'static) {
        unsafe {
            let config: *mut AnyObject = msg_send![ptr(wv), configuration];
            let store: *mut AnyObject = msg_send![config, websiteDataStore];
            let jar: *mut AnyObject = msg_send![store, httpCookieStore];
            let made: Vec<*mut AnyObject> = cookies.iter().map(|c| ns_cookie(c)).filter(|c| !c.is_null()).collect();
            let n = made.len();
            let done = std::cell::RefCell::new(Some(done));
            // The jar runs requests in order, so the last one finishing means they all have.
            let finished = block2::RcBlock::new(move || {
                if let Some(d) = done.borrow_mut().take() {
                    d(n);
                }
            });
            if made.is_empty() {
                finished.call(());
                return;
            }
            for (i, c) in made.iter().enumerate() {
                if i + 1 == n {
                    let _: () = msg_send![jar, setCookie: *c, completionHandler: &*finished];
                } else {
                    let _: () = msg_send![jar, setCookie: *c, completionHandler: std::ptr::null::<block2::Block<dyn Fn()>>()];
                }
            }
        }
    }

    /// The cookie jar of a profile, open tab or not, and its store: without the store held too, WebKit may never answer.
    unsafe fn jar_of(profile: &str) -> (objc2::rc::Retained<AnyObject>, objc2::rc::Retained<AnyObject>) {
        let config = profile_configuration(super::profile_id(profile));
        let store: *mut AnyObject = msg_send![&*config, websiteDataStore];
        let jar: *mut AnyObject = msg_send![store, httpCookieStore];
        (objc2::rc::Retained::retain(jar).expect("a profile has a cookie jar"), objc2::rc::Retained::retain(store).expect("a profile has a store"))
    }

    /// `then` gets the jar, all its cookies, and the domain of each.
    unsafe fn with_cookies(profile: &str, then: impl FnOnce(&AnyObject, Vec<(*mut AnyObject, String)>) + 'static) {
        let (jar, store) = jar_of(profile);
        let (held, then) = (jar.clone(), std::cell::Cell::new(Some(then)));
        let got = block2::RcBlock::new(move |all: *mut AnyObject| {
            let _ = &store;
            let Some(then) = then.take() else { return };
            let n: usize = if all.is_null() { 0 } else { msg_send![all, count] };
            let list = (0..n)
                .map(|i| {
                    let c: *mut AnyObject = msg_send![all, objectAtIndex: i];
                    let d: *mut objc2_foundation::NSString = msg_send![c, domain];
                    (c, if d.is_null() { String::new() } else { (*d).to_string() })
                })
                .collect();
            then(&held, list);
        });
        let _: () = msg_send![&*jar, getAllCookies: &*got];
    }

    pub fn cookies_for_chromium(profile: &str, done: impl FnOnce(Vec<serde_json::Value>) + 'static) {
        unsafe {
            let (jar, store) = jar_of(profile);
            let held = (jar.clone(), store);
            crate::chromium_view::jar_cookies(objc2::rc::Retained::as_ptr(&jar).cast_mut(), None, move |all| {
                let _ = &held;
                done(all);
            });
        }
    }

    pub fn cookie_domains(profile: &str, done: impl FnOnce(Vec<String>) + 'static) {
        unsafe { with_cookies(profile, move |_, all| done(all.into_iter().map(|c| c.1).collect())) }
    }

    /// WebKit writes cookies down some seconds later; this does it now, so that quitting straight after loses nothing.
    unsafe fn write_cookies(jar: &AnyObject, done: impl FnOnce() + 'static) {
        let can: bool = msg_send![jar, respondsToSelector: objc2::sel!(_flushCookiesToDiskWithCompletionHandler:)];
        if !can {
            return done();
        }
        let done = std::cell::Cell::new(Some(done));
        let then = block2::RcBlock::new(move || done.take().into_iter().for_each(|d| d()));
        let _: () = msg_send![jar, _flushCookiesToDiskWithCompletionHandler: &*then];
    }

    pub fn add_cookies(profile: &str, cookies: Vec<super::Cookie>, done: impl FnOnce() + 'static) {
        unsafe {
            let (jar, store) = jar_of(profile);
            let made: Vec<*mut AnyObject> = cookies.iter().map(|c| ns_cookie(c)).filter(|c| !c.is_null()).collect();
            let (left, done) = (std::cell::Cell::new(made.len()), std::cell::Cell::new(Some(done)));
            if made.is_empty() {
                return done.take().into_iter().for_each(|d| d());
            }
            let held = (jar.clone(), store);
            let one = block2::RcBlock::new(move || {
                left.set(left.get() - 1);
                if left.get() == 0 {
                    if let Some(done) = done.take() {
                        let kept = held.clone();
                        write_cookies(&held.0, move || {
                            let _ = &kept;
                            done()
                        });
                    }
                }
            });
            for c in made {
                let _: () = msg_send![&*jar, setCookie: c, completionHandler: &*one];
            }
        }
    }

    /// `done` gets how many of them are still there afterwards.
    pub fn forget_cookies(profile: &str, of: impl Fn(&str) -> bool + 'static, done: impl FnOnce(usize) + 'static) {
        let name = profile.to_string();
        unsafe {
            // Kept until Valerie quits: WebKit writes deletions down later, and forgets them if the store goes first.
            std::mem::forget(jar_of(profile));
            with_cookies(profile, move |jar, all| {
                let gone: Vec<*mut AnyObject> = all.iter().filter(|c| of(&c.1)).map(|c| c.0).collect();
                if gone.is_empty() {
                    return done(0);
                }
                let (left, then) = (std::cell::Cell::new(gone.len()), std::cell::Cell::new(Some((of, done))));
                let jar_after = objc2::rc::Retained::retain(std::ptr::from_ref(jar).cast_mut()).expect("a cookie jar");
                let one = block2::RcBlock::new(move || {
                    left.set(left.get() - 1);
                    if left.get() == 0 {
                        if let Some((of, done)) = then.take() {
                            let name = name.clone();
                            write_cookies(&jar_after, move || cookie_domains(&name, move |all| done(all.iter().filter(|d| of(d)).count())));
                        }
                    }
                });
                for c in gone {
                    let _: () = msg_send![jar, deleteCookie: c, completionHandler: &*one];
                }
            })
        }
    }

    /// "b1cc7f6a-8f82-…" → its 16 bytes.
    fn uuid_bytes(s: &str) -> Result<[u8; 16], ()> {
        let hex: String = s.chars().filter(|c| *c != '-').collect();
        if hex.len() != 32 {
            return Err(());
        }
        let mut out = [0u8; 16];
        for (i, b) in out.iter_mut().enumerate() {
            *b = u8::from_str_radix(&hex[i * 2..i * 2 + 2], 16).map_err(|_| ())?;
        }
        Ok(out)
    }

    /// Put a picture in any format macOS reads (PNG, JPEG, GIF, WebP, HEIC…) on the clipboard.
    pub fn copy_image(bytes: &[u8]) -> bool {
        use objc2::class;
        unsafe {
            let data: *mut AnyObject = msg_send![class!(NSData), dataWithBytes: bytes.as_ptr().cast::<std::ffi::c_void>(), length: bytes.len()];
            let image: *mut AnyObject = msg_send![class!(NSImage), alloc];
            let image: *mut AnyObject = msg_send![image, initWithData: data];
            if image.is_null() {
                return false;
            }
            let pb: *mut AnyObject = msg_send![class!(NSPasteboard), generalPasteboard];
            let list: *mut AnyObject = msg_send![class!(NSArray), arrayWithObject: image];
            let _: isize = msg_send![pb, clearContents];
            let ok: bool = msg_send![pb, writeObjects: list];
            let _: () = msg_send![image, release];
            ok
        }
    }

    /// The tab's pages before the one showing (after it, `forward`), nearest first: (title, address).
    pub fn history_items(wv: &WebView, forward: bool, at_most: usize) -> Vec<(String, String)> {
        use objc2_foundation::NSString;
        let v = ptr(wv);
        let mut out = Vec::new();
        unsafe {
            let text = |s: *mut NSString| if s.is_null() { String::new() } else { (*s).to_string() };
            let list: *mut AnyObject = msg_send![v, backForwardList];
            if list.is_null() {
                return out;
            }
            for i in 1..=at_most as isize {
                let item: *mut AnyObject = msg_send![list, itemAtIndex: if forward { i } else { -i }];
                if item.is_null() {
                    break;
                }
                let url: *mut AnyObject = msg_send![item, URL];
                let address: *mut NSString = if url.is_null() { std::ptr::null_mut() } else { msg_send![url, absoluteString] };
                let title: *mut NSString = msg_send![item, title];
                out.push((text(title), text(address)));
            }
        }
        out
    }

    /// Go `steps` pages back (negative) or forward through the tab's history.
    pub fn go_history(wv: &WebView, steps: isize) -> bool {
        let v = ptr(wv);
        unsafe {
            let list: *mut AnyObject = msg_send![v, backForwardList];
            if list.is_null() || steps == 0 {
                return false;
            }
            let item: *mut AnyObject = msg_send![list, itemAtIndex: steps];
            if item.is_null() {
                return false;
            }
            let _: *mut AnyObject = msg_send![v, goToBackForwardListItem: item];
            true
        }
    }

    pub fn copy_png(png: &[u8]) -> bool {
        use objc2::class;
        unsafe {
            let pb: *mut AnyObject = msg_send![class!(NSPasteboard), generalPasteboard];
            if pb.is_null() {
                return false;
            }
            let _: isize = msg_send![pb, clearContents];
            let data: *mut AnyObject = msg_send![class!(NSData), dataWithBytes: png.as_ptr().cast::<std::ffi::c_void>(), length: png.len()];
            let ty = objc2_foundation::NSString::from_str("public.png");
            let ok: bool = msg_send![pb, setData: data, forType: &*ty];
            ok
        }
    }

    /// Remove cookies, caches and storage for one site from this webview's profile. Calls `done` with how many
    /// site records were cleared.
    pub fn clear_site_data(wv: &WebView, host: &str, done: impl FnOnce(usize) + 'static) {
        use objc2::class;
        let v = ptr(wv);
        let host = host.to_ascii_lowercase();
        unsafe {
            let config: *mut AnyObject = msg_send![v, configuration];
            let store: *mut AnyObject = msg_send![config, websiteDataStore];
            let _: *mut AnyObject = msg_send![store, retain];
            let types: *mut AnyObject = msg_send![class!(WKWebsiteDataStore), allWebsiteDataTypes];
            let _: *mut AnyObject = msg_send![types, retain];
            let done = std::cell::RefCell::new(Some(done));
            let fetched = block2::RcBlock::new(move |records: *mut AnyObject| {
                let Some(done) = done.borrow_mut().take() else { return };
                let matching: *mut AnyObject = msg_send![class!(NSMutableArray), array];
                let n: usize = msg_send![records, count];
                for i in 0..n {
                    let rec: *mut AnyObject = msg_send![records, objectAtIndex: i];
                    let name: *mut objc2_foundation::NSString = msg_send![rec, displayName];
                    // Records are per registrable domain ("google.com"), which covers its subdomains.
                    let name = if name.is_null() { String::new() } else { (*name).to_string().to_ascii_lowercase() };
                    if !name.is_empty() && (host == name || host.ends_with(&format!(".{name}"))) {
                        let _: () = msg_send![matching, addObject: rec];
                    }
                }
                let count: usize = msg_send![matching, count];
                let done = std::cell::RefCell::new(Some(done));
                let finished = block2::RcBlock::new(move || {
                    if let Some(d) = done.borrow_mut().take() {
                        d(count)
                    }
                });
                let _: () = msg_send![store, removeDataOfTypes: types, forDataRecords: matching, completionHandler: &*finished];
                let _: () = msg_send![types, release];
                let _: () = msg_send![store, release];
            });
            let _: () = msg_send![store, fetchDataRecordsOfTypes: types, completionHandler: &*fetched];
        }
    }

    /// Reload from the server, skipping anything cached.
    pub fn hard_reload(wv: &WebView) {
        let _: *mut AnyObject = unsafe { msg_send![ptr(wv), reloadFromOrigin] };
    }

    pub fn stop_loading(wv: &WebView) {
        let _: () = unsafe { msg_send![ptr(wv), stopLoading] };
    }

    /// Remove every site's cache (and with `cookies`, cookies and storage too) from this webview's profile.
    /// Clear what sites kept in every profile there ever was, and delete the stores of those not in `profiles`.
    pub fn clear_all_profiles(profiles: Vec<[u8; 16]>, done: impl FnOnce() + 'static) {
        use objc2::class;
        /// Counts the stores being cleared; the last one done says so.
        type Left = std::rc::Rc<(std::cell::Cell<usize>, std::cell::RefCell<Option<Box<dyn FnOnce()>>>)>;
        fn one_less(left: &Left) {
            left.0.set(left.0.get() - 1);
            if left.0.get() == 0 {
                if let Some(done) = left.1.borrow_mut().take() {
                    done();
                }
            }
        }
        unsafe fn clear(id: &AnyObject, left: Left) {
            let store: *mut AnyObject = msg_send![class!(WKWebsiteDataStore), dataStoreForIdentifier: id];
            let Some(store) = objc2::rc::Retained::retain(store) else { return one_less(&left) };
            let types: *mut AnyObject = msg_send![class!(WKWebsiteDataStore), allWebsiteDataTypes];
            let since: *mut AnyObject = msg_send![class!(NSDate), distantPast];
            let keep = store.clone();
            let finished = block2::RcBlock::new(move || {
                let _ = &keep;
                one_less(&left);
            });
            let _: () = msg_send![&*store, removeDataOfTypes: types, modifiedSince: since, completionHandler: &*finished];
        }
        let done: std::cell::RefCell<Option<Box<dyn FnOnce()>>> = std::cell::RefCell::new(Some(Box::new(done)));
        let found = block2::RcBlock::new(move |ids: *mut AnyObject| unsafe {
            let n: usize = if ids.is_null() { 0 } else { msg_send![ids, count] };
            // One more than there are, so it isn't over before they have all begun.
            let left: Left = std::rc::Rc::new((std::cell::Cell::new(n + 1), std::cell::RefCell::new(done.borrow_mut().take())));
            for i in 0..n {
                let id: *mut AnyObject = msg_send![ids, objectAtIndex: i];
                let Some(id) = objc2::rc::Retained::retain(id) else {
                    one_less(&left);
                    continue;
                };
                let mut bytes = [0u8; 16];
                let _: () = msg_send![&*id, getUUIDBytes: bytes.as_mut_ptr()];
                if profiles.contains(&bytes) {
                    clear(&id, left.clone());
                    continue;
                }
                let (left, kept) = (left.clone(), id.clone());
                let removed = block2::RcBlock::new(move |error: *mut AnyObject| {
                    // Still in use by a page: emptied then.
                    if error.is_null() { one_less(&left) } else { clear(&kept, left.clone()) }
                });
                let _: () = msg_send![class!(WKWebsiteDataStore), removeDataStoreForIdentifier: &*id, completionHandler: &*removed];
            }
            crate::log::line("page", format!("clearing {n} profiles' site data"));
            one_less(&left);
        });
        let _: () = unsafe { msg_send![class!(WKWebsiteDataStore), fetchAllDataStoreIdentifiers: &*found] };
    }

    pub fn clear_browsing_data(wv: &WebView, cookies: bool, done: impl FnOnce(bool) + 'static) {
        use objc2::class;
        use objc2_foundation::NSString;
        let v = ptr(wv);
        unsafe {
            let config: *mut AnyObject = msg_send![v, configuration];
            let store: *mut AnyObject = msg_send![config, websiteDataStore];
            let _: *mut AnyObject = msg_send![store, retain];
            let types: *mut AnyObject = if cookies {
                msg_send![class!(WKWebsiteDataStore), allWebsiteDataTypes]
            } else {
                // The WKWebsiteDataType… constants are these same strings.
                let set: *mut AnyObject = msg_send![class!(NSMutableSet), set];
                for t in ["WKWebsiteDataTypeDiskCache", "WKWebsiteDataTypeMemoryCache", "WKWebsiteDataTypeFetchCache", "WKWebsiteDataTypeOfflineWebApplicationCache"] {
                    let t = NSString::from_str(t);
                    let _: () = msg_send![set, addObject: &*t];
                }
                set
            };
            let since: *mut AnyObject = msg_send![class!(NSDate), distantPast];
            let done = std::cell::RefCell::new(Some(done));
            let finished = block2::RcBlock::new(move || {
                let _: () = msg_send![store, release];
                if let Some(d) = done.borrow_mut().take() {
                    d(true)
                }
            });
            let _: () = msg_send![store, removeDataOfTypes: types, modifiedSince: since, completionHandler: &*finished];
        }
    }

    /// Opaque CoreGraphics colour, declared so objc2 can check the `^{CGColor=}` encoding.
    #[repr(C)]
    pub struct CGColor {
        _private: [u8; 0],
    }
    unsafe impl objc2::encode::RefEncode for CGColor {
        const ENCODING_REF: objc2::encode::Encoding = objc2::encode::Encoding::Pointer(&objc2::encode::Encoding::Struct("CGColor", &[]));
    }

    /// A border drawn by the view's layer (follows its rounded corners); width 0 removes it.
    pub fn set_border(wv: &WebView, width: f64, rgba: [f64; 4]) {
        use objc2::class;
        let v = ptr(wv);
        unsafe {
            let _: () = msg_send![v, setWantsLayer: true];
            let layer: *mut AnyObject = msg_send![v, layer];
            if layer.is_null() {
                return;
            }
            if width > 0.0 {
                let color: *mut AnyObject = msg_send![class!(NSColor), colorWithSRGBRed: rgba[0], green: rgba[1], blue: rgba[2], alpha: rgba[3]];
                let cg: *const CGColor = msg_send![color, CGColor];
                let _: () = msg_send![layer, setBorderColor: cg];
            }
            let _: () = msg_send![layer, setBorderWidth: width];
        }
    }

    /// Move the window's top edge up by `dy` points (down when negative), gliding over `secs`, the bottom staying put;
    /// false when growing would pass the top of the screen's usable area.
    pub fn grow_window_top(window: &tao::window::Window, dy: f64, secs: f64) -> bool {
        use objc2_foundation::NSRect;
        use tao::platform::macos::WindowExtMacOS;
        let w = window.ns_window() as *mut AnyObject;
        unsafe {
            let mut frame: NSRect = msg_send![w, frame];
            let screen: *mut AnyObject = msg_send![w, screen];
            if dy > 0.0 && !screen.is_null() {
                let usable: NSRect = msg_send![screen, visibleFrame];
                if frame.origin.y + frame.size.height + dy > usable.origin.y + usable.size.height + 0.5 {
                    return false;
                }
            }
            frame.size.height += dy;
            if secs > 0.0 {
                animate_curve(secs, "easeOut", || {
                    let animator: *mut AnyObject = msg_send![w, animator];
                    let _: () = msg_send![animator, setFrame: frame, display: true];
                });
            } else {
                let _: () = msg_send![w, setFrame: frame, display: true];
            }
        }
        true
    }

    /// Points between the window's top and the top of its screen's usable area (below the menu bar).
    pub fn room_above(window: &tao::window::Window) -> f64 {
        use objc2_foundation::NSRect;
        use tao::platform::macos::WindowExtMacOS;
        let w = window.ns_window() as *mut AnyObject;
        unsafe {
            let frame: NSRect = msg_send![w, frame];
            let screen: *mut AnyObject = msg_send![w, screen];
            if screen.is_null() {
                return f64::MAX;
            }
            let usable: NSRect = msg_send![screen, visibleFrame];
            usable.origin.y + usable.size.height - (frame.origin.y + frame.size.height)
        }
    }

    /// Move the window down so `need` points of its screen's usable area are free above it, shorter if it must be.
    pub fn make_room_above(window: &tao::window::Window, need: f64) {
        use objc2_foundation::NSRect;
        use tao::platform::macos::WindowExtMacOS;
        let w = window.ns_window() as *mut AnyObject;
        unsafe {
            let mut frame: NSRect = msg_send![w, frame];
            let screen: *mut AnyObject = msg_send![w, screen];
            if screen.is_null() {
                return;
            }
            let usable: NSRect = msg_send![screen, visibleFrame];
            let top = usable.origin.y + usable.size.height - need;
            if frame.origin.y + frame.size.height <= top + 0.5 {
                return;
            }
            frame.size.height = frame.size.height.min(usable.size.height - need);
            frame.origin.y = (top - frame.size.height).max(usable.origin.y);
            let _: () = msg_send![w, setFrame: frame, display: true];
        }
    }

    /// Do what System Settings says a title-bar double-click does: zoom (also for "Fill"), minimize or nothing.
    pub fn title_bar_double_click(window: &tao::window::Window) {
        use tao::platform::macos::WindowExtMacOS;
        let w = window.ns_window() as *mut AnyObject;
        unsafe {
            let defaults: *mut AnyObject = msg_send![objc2::class!(NSUserDefaults), standardUserDefaults];
            let key = objc2_foundation::NSString::from_str("AppleActionOnDoubleClick");
            let action: Option<objc2::rc::Retained<objc2_foundation::NSString>> = msg_send![defaults, stringForKey: &*key];
            match action.map(|a| a.to_string()).as_deref() {
                Some("Minimize") => {
                    let _: () = msg_send![w, miniaturize: std::ptr::null::<AnyObject>()];
                }
                Some("None") => {}
                _ => {
                    let _: () = msg_send![w, zoom: std::ptr::null::<AnyObject>()];
                }
            }
        }
    }

    pub fn set_traffic_lights_hidden(window: &tao::window::Window, hidden: bool) {
        use tao::platform::macos::WindowExtMacOS;
        let w = window.ns_window() as *mut AnyObject;
        unsafe {
            for b in 0usize..3 {
                let btn: *mut AnyObject = msg_send![w, standardWindowButton: b];
                if !btn.is_null() {
                    let _: () = msg_send![btn, setHidden: hidden];
                }
            }
        }
    }

    /// Moves the red / yellow / green buttons so their centres sit `centre` points below the window's top, shifting
    /// them right by as much as they move down so the gaps to the top and left edges stay equal to each other.
    pub fn place_traffic_lights(window: &tao::window::Window, centre: f64) {
        use objc2_foundation::{NSPoint, NSRect, NSSize};
        use std::sync::OnceLock;
        use tao::platform::macos::WindowExtMacOS;
        static DEFAULT: OnceLock<(f64, f64)> = OnceLock::new(); // where macOS first put the close button: (left, top)
        let w = window.ns_window() as *mut AnyObject;
        unsafe {
            let close: *mut AnyObject = msg_send![w, standardWindowButton: 0usize];
            let mini: *mut AnyObject = msg_send![w, standardWindowButton: 1usize];
            if close.is_null() || mini.is_null() {
                return;
            }
            let bar: *mut AnyObject = msg_send![close, superview];
            let container: *mut AnyObject = if bar.is_null() { bar } else { msg_send![bar, superview] };
            if container.is_null() {
                return;
            }
            let win_frame: NSRect = msg_send![w, frame];
            let b: NSRect = msg_send![close, frame];
            let m: NSRect = msg_send![mini, frame];
            let spacing = m.origin.x - b.origin.x;
            let &(left, top) = DEFAULT.get_or_init(|| {
                let r: NSRect = msg_send![bar, convertRect: b, toView: std::ptr::null_mut::<AnyObject>()];
                (r.origin.x, win_frame.size.height - (r.origin.y + r.size.height))
            });
            let down = centre - b.size.height / 2.0 - top;
            let (left, top) = (left + down, top + down);
            // A strip as tall as the buttons plus the same gap above and below, so flipped or not they land at `top`.
            let height = top * 2.0 + b.size.height;
            let strip = NSRect::new(NSPoint::new(0.0, win_frame.size.height - height), NSSize::new(win_frame.size.width, height));
            let _: () = msg_send![container, setFrame: strip];
            for i in 0usize..3 {
                let btn: *mut AnyObject = msg_send![w, standardWindowButton: i];
                if !btn.is_null() {
                    let _: () = msg_send![btn, setFrameOrigin: NSPoint::new(left + i as f64 * spacing, top)];
                }
            }
        }
    }

    pub fn allow_magnification(wv: &WebView, on: bool) {
        unsafe {
            let _: () = msg_send![ptr(wv), setAllowsMagnification: on];
        }
    }

    /// The view's appearance decides `prefers-color-scheme`: dark asks sites for their dark look; none follows the Mac.
    pub fn prefer_dark(wv: &WebView, dark: bool) {
        unsafe {
            let look: *mut AnyObject = if dark {
                let name = objc2_foundation::NSString::from_str("NSAppearanceNameDarkAqua");
                msg_send![objc2::class!(NSAppearance), appearanceNamed: &*name]
            } else {
                std::ptr::null_mut()
            };
            let _: () = msg_send![ptr(wv), setAppearance: look];
        }
    }

    pub fn make_floating_panel(window: &tao::window::Window) {
        use objc2::runtime::{AnyClass, Bool, ClassBuilder, Sel};
        use objc2::{class, sel};
        use tao::platform::macos::WindowExtMacOS;
        static PANEL: std::sync::OnceLock<&'static AnyClass> = std::sync::OnceLock::new();
        extern "C-unwind" fn yes(_: &AnyObject, _: Sel) -> Bool {
            Bool::YES
        }
        extern "C-unwind" fn no(_: &AnyObject, _: Sel) -> Bool {
            Bool::NO
        }
        let cls = *PANEL.get_or_init(|| {
            let mut b = ClassBuilder::new(c"ValerieFloatingPanel", class!(NSPanel)).expect("panel class");
            // The same field tao's window class adds, so the two are the same size (and tao can still read it).
            b.add_ivar::<Bool>(c"focusable");
            unsafe {
                b.add_method(sel!(canBecomeKeyWindow), yes as extern "C-unwind" fn(_, _) -> _);
                b.add_method(sel!(canBecomeMainWindow), no as extern "C-unwind" fn(_, _) -> _);
            }
            b.register()
        });
        let w = window.ns_window() as *mut AnyObject;
        unsafe {
            // tao made an NSWindow; a non-activating panel is what lets it take keys while another app stays in front.
            AnyObject::set_class(&*w, cls);
            let mask: usize = msg_send![w, styleMask];
            let _: () = msg_send![w, setStyleMask: mask | (1 << 7)];
            let _: () = msg_send![w, setFloatingPanel: true];
            let _: () = msg_send![w, setHidesOnDeactivate: false];
            let _: () = msg_send![w, setLevel: 25isize];
            // Every Space, and over full-screen apps.
            let _: () = msg_send![w, setCollectionBehavior: (1usize << 0) | (1 << 8)];
            let _: () = msg_send![w, setHasShadow: true];
        }
    }

    pub fn show_floating_panel(window: &tao::window::Window) {
        use tao::platform::macos::WindowExtMacOS;
        let w = window.ns_window() as *mut AnyObject;
        unsafe {
            let _: () = msg_send![w, orderFrontRegardless];
            let _: () = msg_send![w, makeKeyWindow];
            let _: () = msg_send![w, invalidateShadow];
        }
    }

    pub fn set_window_opacity(window: &tao::window::Window, alpha: f64) {
        use tao::platform::macos::WindowExtMacOS;
        let w = window.ns_window() as *mut AnyObject;
        unsafe {
            let _: () = msg_send![w, setAlphaValue: alpha];
        }
    }

    thread_local! {
        static EFFECT: std::cell::Cell<*mut AnyObject> = const { std::cell::Cell::new(std::ptr::null_mut()) };
    }

    /// Frosted glass behind the sidebar view (`material`: 0 = none), or Liquid Glass where macOS has it (`glass`).
    /// The sidebar's webview stops drawing its own background so the glass shows through wherever its page is see-through.
    pub fn set_vibrancy(window: &tao::window::Window, sidebar: &WebView, material: isize, glass: bool) {
        use objc2::class;
        use tao::platform::macos::WindowExtMacOS;
        let content = window.ns_view() as *mut AnyObject;
        let glass = if glass { objc2::runtime::AnyClass::get(c"NSGlassEffectView") } else { None };
        unsafe {
            // Liquid Glass only shows the desktop through a window that isn't solid itself.
            let win = window.ns_window() as *mut AnyObject;
            let color: *mut AnyObject = if glass.is_some() { msg_send![class!(NSColor), clearColor] } else { msg_send![class!(NSColor), windowBackgroundColor] };
            let solid: bool = msg_send![win, isOpaque];
            if solid == glass.is_some() {
                let _: () = msg_send![win, setOpaque: glass.is_none()];
                let _: () = msg_send![win, setBackgroundColor: color];
            }
            let old = EFFECT.with(|e| e.replace(std::ptr::null_mut()));
            if !old.is_null() {
                let _: () = msg_send![old, removeFromSuperview];
                let _: () = msg_send![old, release];
            }
            let no_bg = objc2_foundation::NSNumber::numberWithBool(material == 0);
            let _: () = msg_send![ptr(sidebar), setValue: &*no_bg, forKey: &*objc2_foundation::NSString::from_str("drawsBackground")];
            if material == 0 || content.is_null() {
                return;
            }
            let frame: objc2_foundation::NSRect = msg_send![content, bounds];
            let v: *mut AnyObject = msg_send![glass.unwrap_or(class!(NSVisualEffectView)), alloc];
            let v: *mut AnyObject = msg_send![v, initWithFrame: frame];
            if glass.is_some() {
                let _: () = msg_send![v, setCornerRadius: 0f64]; // the window rounds its own corners
            } else {
                let _: () = msg_send![v, setMaterial: material];
                let _: () = msg_send![v, setBlendingMode: 0isize]; // behind the window
                let _: () = msg_send![v, setState: 1isize]; // always active
            }
            let _: () = msg_send![v, setAutoresizingMask: 18usize]; // width and height follow the window
            let _: () = msg_send![content, addSubview: v, positioned: -1isize, relativeTo: std::ptr::null_mut::<AnyObject>()];
            EFFECT.with(|e| e.set(v));
        }
    }

    /// The glass follows the space's theme, not the Mac's light or dark mode: a light theme's dark words need light glass.
    pub fn set_backing_light(light: bool) {
        let v = EFFECT.with(|e| e.get());
        if v.is_null() {
            return;
        }
        unsafe {
            let name = objc2_foundation::NSString::from_str(if light { "NSAppearanceNameAqua" } else { "NSAppearanceNameDarkAqua" });
            let look: *mut AnyObject = msg_send![objc2::class!(NSAppearance), appearanceNamed: &*name];
            let now: *mut AnyObject = msg_send![v, appearance];
            if now != look {
                let _: () = msg_send![v, setAppearance: look];
            }
        }
    }

    pub fn icon_style() -> crate::app_icons::Style {
        let defaults = objc2_foundation::NSUserDefaults::standardUserDefaults();
        crate::app_icons::Style::read(|key| defaults.stringForKey(&objc2_foundation::NSString::from_str(key)).map(|s| s.to_string()))
    }

    /// A copy of an image, 512 pixels wide, with its grays colored. None if there's no memory for it.
    unsafe fn recolored(img: &AnyObject, recolor: &crate::app_icons::Recolor) -> Option<objc2::rc::Retained<AnyObject>> {
        use objc2::{class, rc::Retained};
        use objc2_foundation::{NSPoint, NSRect, NSSize, NSString};
        const SIDE: isize = 512;
        let planes: *mut *mut u8 = std::ptr::null_mut();
        let rep: Option<Retained<AnyObject>> = msg_send![msg_send![class!(NSBitmapImageRep), alloc], initWithBitmapDataPlanes: planes,
            pixelsWide: SIDE, pixelsHigh: SIDE, bitsPerSample: 8isize, samplesPerPixel: 4isize, hasAlpha: true, isPlanar: false,
            colorSpaceName: &*NSString::from_str("NSDeviceRGBColorSpace"), bytesPerRow: SIDE * 4, bitsPerPixel: 32isize];
        let rep = rep?;
        let context: Option<Retained<AnyObject>> = msg_send![class!(NSGraphicsContext), graphicsContextWithBitmapImageRep: &*rep];
        let context = context?;
        let size = NSSize::new(SIDE as f64, SIDE as f64);
        let _: () = msg_send![class!(NSGraphicsContext), saveGraphicsState];
        let _: () = msg_send![class!(NSGraphicsContext), setCurrentContext: &*context];
        let _: () = msg_send![img, drawInRect: NSRect::new(NSPoint::new(0.0, 0.0), size)];
        let _: () = msg_send![&*context, flushGraphics];
        let _: () = msg_send![class!(NSGraphicsContext), restoreGraphicsState];
        let pixels: *mut u8 = msg_send![&*rep, bitmapData];
        if pixels.is_null() {
            return None;
        }
        recolor.apply(std::slice::from_raw_parts_mut(pixels, (SIDE * SIDE * 4) as usize));
        let out: Retained<AnyObject> = msg_send![msg_send![class!(NSImage), alloc], initWithSize: size];
        let _: () = msg_send![&*out, addRepresentation: &*rep];
        Some(out)
    }

    pub fn set_app_icon(picture: Option<&[u8]>, recolor: Option<&crate::app_icons::Recolor>) {
        use objc2::class;
        unsafe {
            let app: *mut AnyObject = msg_send![class!(NSApplication), sharedApplication];
            let img: Option<objc2::rc::Retained<AnyObject>> = picture.and_then(|b| {
                let data = objc2_foundation::NSData::with_bytes(b);
                msg_send![msg_send![class!(NSImage), alloc], initWithData: &*data]
            });
            let img = img.map(|i| recolor.and_then(|r| recolored(&i, r)).unwrap_or(i));
            let _: () = msg_send![app, setApplicationIconImage: img.as_deref()];
        }
    }

    thread_local! {
        static DOCK_MENU: std::cell::Cell<*mut AnyObject> = const { std::cell::Cell::new(std::ptr::null_mut()) };
        static STATUS_ITEM: std::cell::Cell<*mut AnyObject> = const { std::cell::Cell::new(std::ptr::null_mut()) };
    }

    /// The Dock icon's right-click menu (an NSMenu, or null for none).
    pub fn set_dock_menu(menu: *mut AnyObject) {
        use objc2::runtime::{AnyClass, Imp, Sel};
        use objc2::{class, sel};
        static ONCE: std::sync::Once = std::sync::Once::new();
        DOCK_MENU.with(|d| d.set(menu));
        ONCE.call_once(|| unsafe {
            let app: *mut AnyObject = msg_send![class!(NSApplication), sharedApplication];
            let delegate: *mut AnyObject = msg_send![app, delegate];
            if delegate.is_null() {
                return;
            }
            unsafe extern "C-unwind" fn dock_menu(_: *mut AnyObject, _: Sel, _: *mut AnyObject) -> *mut AnyObject {
                DOCK_MENU.with(|d| d.get())
            }
            let cls = (*delegate).class() as *const AnyClass as *mut AnyClass;
            objc2::ffi::class_addMethod(cls, sel!(applicationDockMenu:), std::mem::transmute::<*const (), Imp>(dock_menu as *const ()), c"@@:@".as_ptr());
        });
    }

    /// An icon at the right of the menu bar showing `title` and opening `menu` (empty title removes it).
    pub fn set_status_item(title: &str, menu: *mut AnyObject) {
        use objc2::class;
        unsafe {
            let bar: *mut AnyObject = msg_send![class!(NSStatusBar), systemStatusBar];
            let mut item = STATUS_ITEM.with(|s| s.get());
            if title.is_empty() {
                if !item.is_null() {
                    let _: () = msg_send![bar, removeStatusItem: item];
                    let _: () = msg_send![item, release];
                    STATUS_ITEM.with(|s| s.set(std::ptr::null_mut()));
                }
                return;
            }
            if item.is_null() {
                item = msg_send![bar, statusItemWithLength: -1.0f64];
                let _: *mut AnyObject = msg_send![item, retain];
                STATUS_ITEM.with(|s| s.set(item));
            }
            let button: *mut AnyObject = msg_send![item, button];
            if !button.is_null() {
                let _: () = msg_send![button, setTitle: &*objc2_foundation::NSString::from_str(title)];
            }
            let _: () = msg_send![item, setMenu: menu];
        }
    }

    /// Ask where to save a file (a save panel); None when cancelled.
    pub fn save_panel(name: &str, folder: &std::path::Path) -> Option<std::path::PathBuf> {
        use objc2::class;
        unsafe {
            let panel: *mut AnyObject = msg_send![class!(NSSavePanel), savePanel];
            let _: () = msg_send![panel, setNameFieldStringValue: &*objc2_foundation::NSString::from_str(name)];
            let dir: *mut AnyObject = msg_send![class!(NSURL), fileURLWithPath: &*objc2_foundation::NSString::from_str(&folder.to_string_lossy()), isDirectory: true];
            let _: () = msg_send![panel, setDirectoryURL: dir];
            let r: isize = msg_send![panel, runModal];
            if r != 1 {
                return None;
            }
            let url: *mut AnyObject = msg_send![panel, URL];
            let path: *mut objc2_foundation::NSString = if url.is_null() { std::ptr::null_mut() } else { msg_send![url, path] };
            (!path.is_null()).then(|| std::path::PathBuf::from((*path).to_string()))
        }
    }

    // ---------- shortcuts that work in every app (Carbon hot keys: no special permission needed) ----------
    #[repr(C)]
    struct EventTypeSpec {
        class: u32,
        kind: u32,
    }
    #[repr(C)]
    #[derive(Clone, Copy)]
    struct HotKeyId {
        signature: u32,
        id: u32,
    }
    #[link(name = "Carbon", kind = "framework")]
    extern "C" {
        fn GetApplicationEventTarget() -> *mut std::ffi::c_void;
        fn InstallEventHandler(
            target: *mut std::ffi::c_void,
            handler: extern "C" fn(*mut std::ffi::c_void, *mut std::ffi::c_void, *mut std::ffi::c_void) -> i32,
            count: u32,
            types: *const EventTypeSpec,
            data: *mut std::ffi::c_void,
            out: *mut *mut std::ffi::c_void,
        ) -> i32;
        fn RegisterEventHotKey(code: u32, modifiers: u32, id: HotKeyId, target: *mut std::ffi::c_void, options: u32, out: *mut *mut std::ffi::c_void) -> i32;
        fn UnregisterEventHotKey(key: *mut std::ffi::c_void) -> i32;
        fn GetEventParameter(event: *mut std::ffi::c_void, name: u32, kind: u32, out_kind: *mut u32, size: usize, out_size: *mut usize, data: *mut std::ffi::c_void) -> i32;
    }
    static HOTKEY_FN: std::sync::Mutex<Option<Box<dyn Fn(u32) + Send>>> = std::sync::Mutex::new(None);
    thread_local! {
        static HOTKEYS: std::cell::RefCell<Vec<*mut std::ffi::c_void>> = const { std::cell::RefCell::new(Vec::new()) };
    }
    const fn four(s: &[u8; 4]) -> u32 {
        (s[0] as u32) << 24 | (s[1] as u32) << 16 | (s[2] as u32) << 8 | s[3] as u32
    }
    extern "C" fn on_hotkey(_: *mut std::ffi::c_void, event: *mut std::ffi::c_void, _: *mut std::ffi::c_void) -> i32 {
        let mut id = HotKeyId { signature: 0, id: 0 };
        let ok = unsafe { GetEventParameter(event, four(b"----"), four(b"hkid"), std::ptr::null_mut(), std::mem::size_of::<HotKeyId>(), std::ptr::null_mut(), &mut id as *mut _ as *mut _) };
        if ok == 0 {
            if let Some(f) = HOTKEY_FN.lock().ok().as_ref().and_then(|g| g.as_ref()) {
                f(id.id);
            }
        }
        0
    }

    /// Register global shortcuts as (macOS key code, Carbon modifiers); `on` gets the index of the one pressed.
    /// Returns the ones that couldn't be registered (taken by another app or the system).
    pub fn set_global_hotkeys(keys: &[(u32, u32)], on: impl Fn(u32) + Send + 'static) -> Vec<usize> {
        static ONCE: std::sync::Once = std::sync::Once::new();
        if let Ok(mut f) = HOTKEY_FN.lock() {
            *f = Some(Box::new(on));
        }
        let mut failed = Vec::new();
        unsafe {
            ONCE.call_once(|| {
                let spec = EventTypeSpec { class: four(b"keyb"), kind: 5 };
                let mut r = std::ptr::null_mut();
                InstallEventHandler(GetApplicationEventTarget(), on_hotkey, 1, &spec, std::ptr::null_mut(), &mut r);
            });
            HOTKEYS.with(|h| {
                for k in h.borrow_mut().drain(..) {
                    UnregisterEventHotKey(k);
                }
                for (i, (code, mods)) in keys.iter().enumerate() {
                    let mut r = std::ptr::null_mut();
                    let id = HotKeyId { signature: four(b"VALR"), id: i as u32 };
                    if RegisterEventHotKey(*code, *mods, id, GetApplicationEventTarget(), 0, &mut r) == 0 {
                        h.borrow_mut().push(r);
                    } else {
                        failed.push(i);
                    }
                }
            });
        }
        failed
    }
}

/// This app's WebKit graphics process and how many IOSurfaces it holds. None off macOS, or if macOS won't say.
#[cfg(target_os = "macos")]
pub fn graphics_buffers() -> Option<(i32, u64)> {
    extern "C" {
        fn proc_listallpids(buffer: *mut std::ffi::c_void, size: i32) -> i32;
        fn proc_name(pid: i32, buffer: *mut std::ffi::c_void, size: u32) -> i32;
        fn dlsym(handle: *mut std::ffi::c_void, symbol: *const std::ffi::c_char) -> *mut std::ffi::c_void;
    }
    const RTLD_DEFAULT: *mut std::ffi::c_void = -2isize as *mut std::ffi::c_void;
    // Private but long-standing, so looked up: if a macOS removes it, this just reports nothing.
    let symbol = unsafe { dlsym(RTLD_DEFAULT, c"responsibility_get_pid_responsible_for_pid".as_ptr()) };
    if symbol.is_null() {
        return None;
    }
    let responsible: extern "C" fn(i32) -> i32 = unsafe { std::mem::transmute(symbol) };
    let mut pids = vec![0i32; 8192];
    let found = unsafe { proc_listallpids(pids.as_mut_ptr().cast(), (pids.len() * 4) as i32) };
    // The process answers to whatever started us: ourselves for an app, the terminal for a program run from one.
    let me = responsible(std::process::id() as i32);
    let pid = pids.into_iter().take(found.max(0) as usize).find(|&pid| {
        let mut name = [0u8; 64];
        let n = unsafe { proc_name(pid, name.as_mut_ptr().cast(), name.len() as u32) };
        n > 0 && &name[..n as usize] == b"com.apple.WebKit.GPU" && responsible(pid) == me
    })?;
    let out = command("/usr/bin/footprint").args(["-p", &pid.to_string()]).output().ok()?;
    Some((pid, surfaces_in_footprint(&String::from_utf8_lossy(&out.stdout))?))
}

#[cfg(not(target_os = "macos"))]
pub fn graphics_buffers() -> Option<(i32, u64)> {
    None
}

/// The count on `footprint`'s IOSurface row: "113 MB  0 B  2846 MB  3290  IOSurface".
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
fn surfaces_in_footprint(report: &str) -> Option<u64> {
    let row = report.lines().find(|l| l.trim_end().ends_with(" IOSurface"))?;
    row.split_whitespace().rev().nth(1)?.parse().ok()
}

/// Ends a helper process of ours; WebKit starts a new one by itself.
pub fn stop_process(pid: i32) {
    #[cfg(unix)]
    {
        extern "C" {
            fn kill(pid: i32, signal: i32) -> i32;
        }
        const SIGKILL: i32 = 9;
        unsafe { kill(pid, SIGKILL) };
    }
    #[cfg(not(unix))]
    let _ = pid;
}

/// Non-tab WebKit WebContent processes owned by this Valerie app (e.g. extension background processes) with their
/// physical memory footprint in bytes. Fast and subprocess-free (`proc_pid_rusage`); empty when not launched as an app.
#[cfg(target_os = "macos")]
pub fn extension_memory_candidates(exclude_pids: &[u32]) -> Vec<(i32, u64)> {
    extern "C" {
        fn proc_listallpids(buffer: *mut std::ffi::c_void, size: i32) -> i32;
        fn proc_name(pid: i32, buffer: *mut std::ffi::c_void, size: u32) -> i32;
        fn proc_pid_rusage(pid: i32, flavor: i32, buffer: *mut std::ffi::c_void) -> i32;
        fn dlsym(handle: *mut std::ffi::c_void, symbol: *const std::ffi::c_char) -> *mut std::ffi::c_void;
    }
    const RTLD_DEFAULT: *mut std::ffi::c_void = -2isize as *mut std::ffi::c_void;
    let symbol = unsafe { dlsym(RTLD_DEFAULT, c"responsibility_get_pid_responsible_for_pid".as_ptr()) };
    if symbol.is_null() {
        return vec![];
    }
    let responsible: extern "C" fn(i32) -> i32 = unsafe { std::mem::transmute(symbol) };
    let me = std::process::id() as i32;
    if responsible(me) != me {
        return vec![];
    }
    let mut pids = vec![0i32; 8192];
    let found = unsafe { proc_listallpids(pids.as_mut_ptr().cast(), (pids.len() * 4) as i32) };
    let mut out = Vec::new();
    for pid in pids.into_iter().take(found.max(0) as usize).filter(|&p| p > 0) {
        if exclude_pids.contains(&(pid as u32)) {
            continue;
        }
        let mut name = [0u8; 64];
        let n = unsafe { proc_name(pid, name.as_mut_ptr().cast(), name.len() as u32) };
        if n <= 0 || !name[..n as usize].starts_with(b"com.apple.WebKit.WebContent") {
            continue;
        }
        if responsible(pid) != me {
            continue;
        }
        let mut ru = [0u64; 48];
        if unsafe { proc_pid_rusage(pid, 4, ru.as_mut_ptr().cast()) } == 0 {
            // rusage_info_v4: ri_phys_footprint is at index 2 + 7.
            out.push((pid, ru[2 + 7]));
        }
    }
    out
}

#[cfg(not(target_os = "macos"))]
pub fn extension_memory_candidates(_exclude_pids: &[u32]) -> Vec<(i32, u64)> {
    vec![]
}

#[cfg(test)]
mod graphics_tests {
    #[test]
    fn reads_the_surface_count() {
        let report = "   Dirty  Clean  Reclaimable  Regions  Category\n 113 MB  0 B  2846 MB  3290    IOSurface\n";
        assert_eq!(super::surfaces_in_footprint(report), Some(3290));
        assert_eq!(super::surfaces_in_footprint("no such row"), None);
    }
}

/// Seconds since the keyboard or mouse was last used (0 where that can't be known).
pub fn idle_seconds() -> f64 {
    #[cfg(target_os = "macos")]
    {
        #[link(name = "CoreGraphics", kind = "framework")]
        extern "C" {
            fn CGEventSourceSecondsSinceLastEventType(state: i32, event_type: u32) -> f64;
        }
        // kCGEventSourceStateCombinedSessionState, kCGAnyInputEventType
        unsafe { CGEventSourceSecondsSinceLastEventType(0, u32::MAX) }
    }
    #[cfg(not(target_os = "macos"))]
    0.0
}

/// Seconds since a key, a mouse button or scrolling was last used. Not mouse movement: apps that keep a Mac awake (Amphetamine)
/// move the pointer every minute, and you'd never count as away.
pub fn hands_off_seconds() -> f64 {
    #[cfg(target_os = "macos")]
    {
        #[link(name = "CoreGraphics", kind = "framework")]
        extern "C" {
            fn CGEventSourceSecondsSinceLastEventType(state: i32, event_type: u32) -> f64;
        }
        // Left, right and other button down, dragging, key down, modifier keys, scrolling.
        [1, 3, 25, 6, 10, 12, 22].into_iter().map(|kind| unsafe { CGEventSourceSecondsSinceLastEventType(0, kind) }).fold(f64::INFINITY, f64::min)
    }
    #[cfg(not(target_os = "macos"))]
    0.0
}

/// Whether ⌘ (Ctrl elsewhere) is down right now, asked of the system so it's right wherever focus is; None where that can't be known.
pub fn primary_modifier_held() -> Option<bool> {
    #[cfg(target_os = "macos")]
    {
        #[link(name = "CoreGraphics", kind = "framework")]
        extern "C" {
            fn CGEventSourceFlagsState(state: i32) -> u64;
        }
        // kCGEventSourceStateCombinedSessionState, kCGEventFlagMaskCommand
        Some(unsafe { CGEventSourceFlagsState(0) } & 0x10_0000 != 0)
    }
    #[cfg(target_os = "windows")]
    {
        use windows::Win32::UI::Input::KeyboardAndMouse::{GetAsyncKeyState, VK_CONTROL};
        Some(unsafe { GetAsyncKeyState(VK_CONTROL.0 as i32) } < 0)
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    None
}

/// Whether a key (other than ⌘, ⇧ and such), a mouse button or the scroll wheel was used in the last `secs` seconds, in
/// any app. None: this system doesn't say.
pub fn used_within(secs: f64) -> Option<bool> {
    #[cfg(target_os = "macos")]
    {
        #[link(name = "CoreGraphics", kind = "framework")]
        extern "C" {
            fn CGEventSourceSecondsSinceLastEventType(state: i32, kind: u32) -> f64;
        }
        // kCGEventKeyDown, the three mouse-down events, kCGEventScrollWheel
        Some([10, 1, 3, 25, 22].iter().any(|k| unsafe { CGEventSourceSecondsSinceLastEventType(0, *k) } < secs))
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = secs;
        None
    }
}

/// Bring Valerie in front of other apps.
pub fn activate_app() {
    #[cfg(target_os = "macos")]
    unsafe {
        use objc2::{class, msg_send};
        let app: *mut objc2::runtime::AnyObject = msg_send![class!(NSApplication), sharedApplication];
        let _: () = msg_send![app, activateIgnoringOtherApps: true];
    }
}

/// The process id of the app in front (macOS), so a global shortcut can hand focus back to it afterwards.
pub fn frontmost_app() -> Option<i32> {
    #[cfg(target_os = "macos")]
    unsafe {
        use objc2::{class, msg_send};
        let ws: *mut objc2::runtime::AnyObject = msg_send![class!(NSWorkspace), sharedWorkspace];
        let app: *mut objc2::runtime::AnyObject = msg_send![ws, frontmostApplication];
        if app.is_null() {
            return None;
        }
        let pid: i32 = msg_send![app, processIdentifier];
        Some(pid)
    }
    #[cfg(not(target_os = "macos"))]
    None
}

/// Make a borderless window a panel that floats over every app and takes the keyboard without bringing the rest of
/// Valerie forward (the command bar opened from another app). macOS only.
pub fn make_floating_panel(window: &tao::window::Window) {
    #[cfg(target_os = "macos")]
    mac::make_floating_panel(window);
    #[cfg(not(target_os = "macos"))]
    let _ = window;
}

/// Show a floating panel in front of every app and give it the keyboard, leaving the app in front as it is.
pub fn show_floating_panel(window: &tao::window::Window) {
    #[cfg(target_os = "macos")]
    mac::show_floating_panel(window);
    #[cfg(not(target_os = "macos"))]
    window.set_visible(true);
}

/// Pinch to zoom a page in and out (gestures.pinch_to_zoom).
pub fn allow_magnification(wv: &WebView, on: bool) {
    #[cfg(target_os = "macos")]
    mac::allow_magnification(wv, on);
    #[cfg(not(target_os = "macos"))]
    let _ = (wv, on);
}

pub fn undo_pinch(wv: &WebView) {
    #[cfg(target_os = "macos")]
    mac::undo_pinch(wv);
    #[cfg(not(target_os = "macos"))]
    let _ = wv;
}

pub fn watch_key_repeats() {
    #[cfg(target_os = "macos")]
    mac::watch_key_repeats();
}

/// Watches for presses of the mouse button, for `take_press`.
pub fn watch_presses() {
    #[cfg(target_os = "macos")]
    mac::watch_presses();
}

/// Whether the user (or an agent's click) pressed the mouse button in this page just now. A press counts once.
pub fn take_press(wv: &WebView) -> bool {
    #[cfg(target_os = "macos")]
    return mac::take_press(wv);
    #[cfg(not(target_os = "macos"))]
    {
        let _ = wv;
        true
    }
}

pub fn key_held() -> bool {
    #[cfg(target_os = "macos")]
    return mac::key_held();
    #[cfg(not(target_os = "macos"))]
    false
}

/// Ask sites for their own dark look (pages.dark_mode: always), or let them follow the computer.
pub fn prefer_dark(wv: &WebView, dark: bool) {
    #[cfg(target_os = "macos")]
    mac::prefer_dark(wv, dark);
    #[cfg(target_os = "windows")]
    {
        use wry::WebViewExtWindows;
        let _ = wv.set_theme(if dark { wry::Theme::Dark } else { wry::Theme::Auto });
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    let _ = (wv, dark);
}

/// How solid the whole window is (window.opacity).
pub fn set_window_opacity(window: &tao::window::Window, alpha: f64) {
    #[cfg(target_os = "macos")]
    mac::set_window_opacity(window, alpha.clamp(0.3, 1.0));
    #[cfg(not(target_os = "macos"))]
    let _ = (window, alpha);
}

/// What's behind the sidebar (window.vibrancy, liquid_glass): "none" | "sidebar" | "window" | "glass".
pub fn set_vibrancy(window: &tao::window::Window, sidebar: &WebView, kind: &str) {
    // NSVisualEffectMaterial: sidebar = 7, under-window background = 21.
    let material = match kind {
        "sidebar" | "glass" => 7,
        "window" => 21,
        _ => 0,
    };
    #[cfg(target_os = "macos")]
    mac::set_vibrancy(window, sidebar, material, kind == "glass");
    #[cfg(not(target_os = "macos"))]
    let _ = (window, sidebar, material);
}

/// Whether what's behind the sidebar (`set_vibrancy`) is light, like the space's theme.
pub fn set_backing_light(light: bool) {
    #[cfg(target_os = "macos")]
    mac::set_backing_light(light);
    #[cfg(not(target_os = "macos"))]
    let _ = light;
}

/// How this computer shows app icons: as they are, dark, clear or tinted.
pub fn icon_style() -> crate::app_icons::Style {
    #[cfg(target_os = "macos")]
    return mac::icon_style();
    #[cfg(not(target_os = "macos"))]
    crate::app_icons::Style::Usual
}

/// Valerie's Dock icon from a picture's bytes (None = the usual icon), with its grays colored if asked.
pub fn set_app_icon(picture: Option<&[u8]>, recolor: Option<&crate::app_icons::Recolor>) {
    #[cfg(target_os = "macos")]
    mac::set_app_icon(picture, recolor);
    #[cfg(not(target_os = "macos"))]
    let _ = (picture, recolor);
}

/// The Dock icon's right-click menu.
pub fn set_dock_menu(menu: Option<&muda::Menu>) {
    #[cfg(target_os = "macos")]
    {
        use muda::ContextMenu;
        mac::set_dock_menu(menu.map_or(std::ptr::null_mut(), |m| m.ns_menu() as *mut objc2::runtime::AnyObject));
    }
    #[cfg(not(target_os = "macos"))]
    let _ = menu;
}

/// An icon in the menu bar (empty title = none) that opens `menu`.
pub fn set_status_item(title: &str, menu: Option<&muda::Menu>) {
    #[cfg(target_os = "macos")]
    {
        use muda::ContextMenu;
        mac::set_status_item(title, menu.map_or(std::ptr::null_mut(), |m| m.ns_menu() as *mut objc2::runtime::AnyObject));
    }
    #[cfg(not(target_os = "macos"))]
    let _ = (title, menu);
}

/// Ask where to save a download; None = cancelled (or not possible here: then the usual folder is used).
pub fn save_panel(name: &str, folder: &std::path::Path) -> Option<Option<std::path::PathBuf>> {
    #[cfg(target_os = "macos")]
    return Some(mac::save_panel(name, folder));
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (name, folder);
        None
    }
}

/// macOS key code and Carbon modifier bits for a shortcut like "Ctrl+Alt+Space" (None if it can't be a global one).
#[allow(deprecated)]
pub fn hotkey_code(accel: &str) -> Option<(u32, u32)> {
    use muda::accelerator::{Accelerator, Code, Modifiers};
    let a: Accelerator = accel.parse().ok()?;
    let m = a.modifiers();
    let mut mods = 0u32;
    if m.contains(Modifiers::SUPER) || m.contains(Modifiers::META) {
        mods |= 1 << 8;
    }
    if m.contains(Modifiers::SHIFT) {
        mods |= 1 << 9;
    }
    if m.contains(Modifiers::ALT) {
        mods |= 1 << 11;
    }
    if m.contains(Modifiers::CONTROL) {
        mods |= 1 << 12;
    }
    let code = match a.key() {
        Code::KeyA => 0x00, Code::KeyS => 0x01, Code::KeyD => 0x02, Code::KeyF => 0x03, Code::KeyH => 0x04, Code::KeyG => 0x05,
        Code::KeyZ => 0x06, Code::KeyX => 0x07, Code::KeyC => 0x08, Code::KeyV => 0x09, Code::KeyB => 0x0B, Code::KeyQ => 0x0C,
        Code::KeyW => 0x0D, Code::KeyE => 0x0E, Code::KeyR => 0x0F, Code::KeyY => 0x10, Code::KeyT => 0x11, Code::Digit1 => 0x12,
        Code::Digit2 => 0x13, Code::Digit3 => 0x14, Code::Digit4 => 0x15, Code::Digit6 => 0x16, Code::Digit5 => 0x17,
        Code::Equal => 0x18, Code::Digit9 => 0x19, Code::Digit7 => 0x1A, Code::Minus => 0x1B, Code::Digit8 => 0x1C,
        Code::Digit0 => 0x1D, Code::BracketRight => 0x1E, Code::KeyO => 0x1F, Code::KeyU => 0x20, Code::BracketLeft => 0x21,
        Code::KeyI => 0x22, Code::KeyP => 0x23, Code::Enter => 0x24, Code::KeyL => 0x25, Code::KeyJ => 0x26, Code::Quote => 0x27,
        Code::KeyK => 0x28, Code::Semicolon => 0x29, Code::Backslash => 0x2A, Code::Comma => 0x2B, Code::Slash => 0x2C,
        Code::KeyN => 0x2D, Code::KeyM => 0x2E, Code::Period => 0x2F, Code::Tab => 0x30, Code::Space => 0x31, Code::Backquote => 0x32,
        Code::Backspace => 0x33, Code::Escape => 0x35, Code::F1 => 0x7A, Code::F2 => 0x78, Code::F3 => 0x63, Code::F4 => 0x76,
        Code::F5 => 0x60, Code::F6 => 0x61, Code::F7 => 0x62, Code::F8 => 0x64, Code::F9 => 0x65, Code::F10 => 0x6D, Code::F11 => 0x67,
        Code::F12 => 0x6F, Code::ArrowLeft => 0x7B, Code::ArrowRight => 0x7C, Code::ArrowDown => 0x7D, Code::ArrowUp => 0x7E,
        _ => return None,
    };
    Some((code, mods))
}

/// Register shortcuts that work in every app; `on` gets the index of the one pressed. Returns the indexes that
/// couldn't be registered.
pub fn set_global_hotkeys(keys: &[(u32, u32)], on: impl Fn(u32) + Send + 'static) -> Vec<usize> {
    #[cfg(target_os = "macos")]
    return mac::set_global_hotkeys(keys, on);
    // macOS only so far: nothing failed, and telling people otherwise on every launch would only nag.
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (keys, on);
        Vec::new()
    }
}

/// Whether the page is using the camera and the microphone right now. Only the Mac can tell; elsewhere both are false.
pub fn capturing(wv: &WebView) -> (bool, bool) {
    #[cfg(target_os = "macos")]
    return mac::capturing(wv);
    #[cfg(not(target_os = "macos"))]
    {
        let _ = wv;
        (false, false)
    }
}

/// The page's address. wry's own `url()` panics on macOS when the page has none (a little window opened straight onto a
/// download), so ask this instead.
pub fn page_url(wv: &WebView) -> Option<String> {
    #[cfg(target_os = "macos")]
    if !mac::has_url(wv) {
        return None;
    }
    wv.url().ok()
}

/// Part of a PNG as a PNG of its own. `part` gets its width and height in pixels, and says left, top, width and height.
pub fn crop_png(png: &[u8], part: impl FnOnce(u32, u32) -> Option<(u32, u32, u32, u32)>) -> Option<Vec<u8>> {
    #[cfg(target_os = "macos")]
    unsafe {
        use objc2::{class, msg_send, rc::Retained, runtime::AnyObject};
        use objc2_foundation::{NSData, NSPoint, NSRect, NSSize};
        let data = NSData::with_bytes(png);
        let whole: Option<Retained<AnyObject>> = msg_send![class!(NSBitmapImageRep), imageRepWithData: &*data];
        let whole = whole?;
        let (wide, high): (isize, isize) = (msg_send![&*whole, pixelsWide], msg_send![&*whole, pixelsHigh]);
        let (x, y, w, h) = part(wide.max(0) as u32, high.max(0) as u32).filter(|p| p.2 > 0 && p.3 > 0)?;
        #[repr(C)]
        struct CGImage(std::ffi::c_void);
        unsafe impl objc2::encode::RefEncode for CGImage {
            const ENCODING_REF: objc2::encode::Encoding = objc2::encode::Encoding::Pointer(&objc2::encode::Encoding::Struct("CGImage", &[]));
        }
        let picture: *mut CGImage = msg_send![&*whole, CGImage];
        if picture.is_null() {
            return None;
        }
        #[link(name = "CoreGraphics", kind = "framework")]
        unsafe extern "C" {
            fn CGImageCreateWithImageInRect(image: *mut CGImage, rect: NSRect) -> *mut CGImage;
            fn CGImageRelease(image: *mut CGImage);
        }
        let cut = CGImageCreateWithImageInRect(picture, NSRect::new(NSPoint::new(x as f64, y as f64), NSSize::new(w as f64, h as f64)));
        if cut.is_null() {
            return None;
        }
        let rep: objc2::rc::Allocated<AnyObject> = msg_send![class!(NSBitmapImageRep), alloc];
        let rep: Option<Retained<AnyObject>> = msg_send![rep, initWithCGImage: cut];
        CGImageRelease(cut);
        let props: Retained<AnyObject> = msg_send![class!(NSDictionary), dictionary];
        // NSBitmapImageFileTypePNG = 4
        let out: Option<Retained<NSData>> = msg_send![&*rep?, representationUsingType: 4usize, properties: &*props];
        out.map(|d| d.to_vec())
    }
    #[cfg(not(target_os = "macos"))]
    {
        let img = image::load_from_memory_with_format(png, image::ImageFormat::Png).ok()?;
        let (x, y, w, h) = part(img.width(), img.height())?;
        let mut out = std::io::Cursor::new(Vec::new());
        img.crop_imm(x, y, w, h).write_to(&mut out, image::ImageFormat::Png).ok()?;
        Some(out.into_inner())
    }
}

/// Cut a page's sound right away; call just before dropping its view.
/// A builder for Valerie's own pages (command bar, chat, little window bars...): on macOS they share the sidebar's web
/// process instead of each starting one of their own.
pub fn ui_builder<'a>(sidebar: &WebView) -> wry::WebViewBuilder<'a> {
    #[cfg(target_os = "macos")]
    {
        use wry::WebViewBuilderExtMacos;
        let config = mac::sharing_process(sidebar);
        wry::WebViewBuilder::new().with_webview_configuration(unsafe { objc2::rc::Retained::cast_unchecked(config) })
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = sidebar;
        wry::WebViewBuilder::new()
    }
}

/// A page's configuration on macOS: the profile's storage, shared process pool, extensions if any, content rules,
/// and (with `mate`) sharing that page's web process.
#[cfg(target_os = "macos")]
pub fn page_configuration(
    id: [u8; 16],
    extensions: Option<objc2::rc::Retained<objc2::runtime::AnyObject>>,
    mate: Option<&WebView>,
    slow_hidden: bool,
) -> Option<objc2::rc::Retained<objc2::runtime::AnyObject>> {
    let config = extensions.unwrap_or_else(|| mac::profile_configuration(id));
    if let Some(m) = mate {
        mac::relate(&config, m);
    }
    if slow_hidden {
        mac::slow_hidden_timers(&config);
    }
    let controller: Option<objc2::rc::Retained<objc2::runtime::AnyObject>> = unsafe { objc2::msg_send![&*config, userContentController] };
    if let Some(c) = controller {
        crate::blocking::mac::prepare(&c);
    }
    Some(config)
}

/// How long a closed page's process gets to finish by itself.
#[cfg(target_os = "macos")]
const CLOSING_TIME: std::time::Duration = std::time::Duration::from_secs(10);

#[cfg(target_os = "macos")]
pub use mac::{closed_pages, popup_processes, processes_of, when_pages_close};

#[cfg(not(target_os = "macos"))]
pub fn when_pages_close(_then: impl Fn() + 'static) {}

#[cfg(not(target_os = "macos"))]
pub fn closed_pages() -> Vec<u32> {
    vec![]
}

#[cfg(not(target_os = "macos"))]
pub fn popup_processes() -> Vec<u32> {
    vec![]
}

#[cfg(not(target_os = "macos"))]
pub fn processes_of(_wv: &WebView) -> Vec<u32> {
    vec![]
}

pub fn reclaim_memory(wv: &WebView) {
    #[cfg(target_os = "macos")]
    mac::reclaim_memory(wv);
    #[cfg(not(target_os = "macos"))]
    let _ = wv;
}

pub fn set_under_page_color(wv: &WebView, hex: &str) {
    #[cfg(target_os = "macos")]
    mac::set_under_page_color(wv, hex);
    #[cfg(not(target_os = "macos"))]
    let _ = (wv, hex);
}

pub fn set_alpha_immediate(wv: &WebView, alpha: f64) {
    #[cfg(target_os = "macos")]
    mac::set_alpha_immediate(wv, alpha);
    #[cfg(not(target_os = "macos"))]
    let _ = (wv, alpha);
}

pub fn set_occlusion_detection(wv: &WebView, enabled: bool) {
    #[cfg(target_os = "macos")]
    mac::set_occlusion_detection(wv, enabled);
    #[cfg(not(target_os = "macos"))]
    let _ = (wv, enabled);
}

/// Wait until any of `paths` is written/renamed/deleted (kqueue EVFILT_VNODE on macOS), or `timeout` elapses.
/// Returns `true` if the OS signaled a filesystem event, `false` on timeout.
pub fn wait_for_fs_change(paths: &[std::path::PathBuf], timeout: std::time::Duration) -> bool {
    #[cfg(target_os = "macos")]
    {
        use std::ffi::{c_int, c_void, CString};
        use std::os::unix::ffi::OsStrExt;
        #[repr(C)]
        #[derive(Clone, Copy)]
        struct KEvent {
            ident: usize,
            filter: i16,
            flags: u16,
            fflags: u32,
            data: isize,
            udata: *mut c_void,
        }
        #[repr(C)]
        struct Timespec {
            tv_sec: isize,
            tv_nsec: isize,
        }
        extern "C" {
            fn kqueue() -> c_int;
            fn kevent(kq: c_int, changelist: *const KEvent, nchanges: c_int, eventlist: *mut KEvent, nevents: c_int, timeout: *const Timespec) -> c_int;
            fn open(path: *const std::ffi::c_char, oflag: c_int, ...) -> c_int;
            fn close(fd: c_int) -> c_int;
        }
        const EVFILT_VNODE: i16 = -4;
        const EV_ADD: u16 = 0x0001;
        const EV_CLEAR: u16 = 0x0020;
        const NOTE_MASK: u32 = 0x01 | 0x02 | 0x04 | 0x08 | 0x20; // DELETE | WRITE | EXTEND | ATTRIB | RENAME
        const O_EVTONLY: c_int = 0x8000;

        let kq = unsafe { kqueue() };
        if kq < 0 {
            std::thread::sleep(timeout);
            return false;
        }
        let mut fds = Vec::with_capacity(paths.len());
        let mut changes = Vec::with_capacity(paths.len());
        for p in paths {
            let Ok(cpath) = CString::new(p.as_os_str().as_bytes()) else { continue };
            let fd = unsafe { open(cpath.as_ptr(), O_EVTONLY) };
            if fd >= 0 {
                fds.push(fd);
                changes.push(KEvent {
                    ident: fd as usize,
                    filter: EVFILT_VNODE,
                    flags: EV_ADD | EV_CLEAR,
                    fflags: NOTE_MASK,
                    data: 0,
                    udata: std::ptr::null_mut(),
                });
            }
        }
        if changes.is_empty() {
            unsafe { close(kq) };
            std::thread::sleep(timeout);
            return false;
        }
        let ts = Timespec { tv_sec: timeout.as_secs() as isize, tv_nsec: timeout.subsec_nanos() as isize };
        let mut out = KEvent { ident: 0, filter: 0, flags: 0, fflags: 0, data: 0, udata: std::ptr::null_mut() };
        let n = unsafe { kevent(kq, changes.as_ptr(), changes.len() as c_int, &mut out, 1, &ts) };
        for fd in fds {
            unsafe { close(fd) };
        }
        unsafe { close(kq) };
        n > 0
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = paths;
        std::thread::sleep(timeout);
        false
    }
}

/// The system and its version, for the log ("macOS Version 26.5.2 (Build 25F84)").
pub fn os_version() -> String {
    #[cfg(target_os = "macos")]
    unsafe {
        let info: *mut objc2::runtime::AnyObject = objc2::msg_send![objc2::class!(NSProcessInfo), processInfo];
        let v: *mut objc2_foundation::NSString = objc2::msg_send![info, operatingSystemVersionString];
        if !v.is_null() {
            return format!("macOS {}", (*v).to_string());
        }
    }
    format!("{} {}", std::env::consts::OS, std::env::consts::ARCH)
}

static PAUSE_WHEN_COVERED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// pages.pause_when_covered, for webviews built from now on.
pub fn set_pause_when_covered(on: bool) {
    PAUSE_WHEN_COVERED.store(on, std::sync::atomic::Ordering::Relaxed);
}

/// Tells `f` when the main window becomes covered (true) or shows again (false); Mac only.
pub fn watch_window_covered(window: &tao::window::Window, f: impl Fn(bool) + 'static) {
    #[cfg(target_os = "macos")]
    mac::watch_window_covered(window, f);
    #[cfg(not(target_os = "macos"))]
    let _ = (window, f);
}

/// macOS: the sidebar hears when trackpad fingers touch and lift (see mac::watch_scroll_phases).
pub fn watch_scroll_phases(wv: &WebView) {
    #[cfg(target_os = "macos")]
    mac::watch_scroll_phases(wv);
    #[cfg(not(target_os = "macos"))]
    let _ = wv;
}

/// Unless pages.pause_when_covered is on, a page keeps drawing while its window is covered or on another desktop.
/// scripts/perf-bench.py (VALERIE_BENCH=1) always needs this: its test window sits behind the owner's.
pub fn stay_drawn_when_covered(wv: &WebView) {
    #[cfg(target_os = "macos")]
    if !PAUSE_WHEN_COVERED.load(std::sync::atomic::Ordering::Relaxed) || std::env::var_os("VALERIE_BENCH").is_some() {
        mac::stay_drawn_when_covered(wv);
    }
    #[cfg(not(target_os = "macos"))]
    let _ = wv;
}

/// A real mouse click in the page at (x, y) CSS pixels, which sites trust like the user's own (macOS and Windows; Linux
/// says it can't). Calls `done` later on the main thread.
pub fn real_click(wv: &WebView, x: f64, y: f64, right: bool, clicks: isize, done: impl FnOnce(Result<(), String>) + 'static) {
    #[cfg(target_os = "macos")]
    done(mac::real_click(wv, x, y, right, clicks));
    #[cfg(target_os = "windows")]
    win::real_click(wv, x, y, right, clicks, Box::new(done));
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        let _ = (wv, x, y, right, clicks);
        done(Err("real clicks aren't available on this system".into()));
    }
}

pub fn silence(wv: &WebView) {
    #[cfg(target_os = "macos")]
    mac::silence(wv);
    #[cfg(target_os = "linux")]
    {
        use webkit2gtk::WebViewExt;
        use wry::WebViewExtUnix;
        wv.webview().set_is_muted(true);
    }
    #[cfg(target_os = "windows")]
    unsafe {
        use webview2_com::Microsoft::Web::WebView2::Win32::ICoreWebView2_8;
        use windows::core::Interface;
        use wry::WebViewExtWindows;
        if let Ok(page) = wv.controller().CoreWebView2().and_then(|p| p.cast::<ICoreWebView2_8>()) {
            let _ = page.SetIsMuted(true);
        }
    }
}

/// Don't keep a picture of what lies outside the view (for a page that never scrolls).
pub fn draw_only_inside(wv: &WebView) {
    #[cfg(target_os = "macos")]
    mac::draw_only_inside(wv);
    #[cfg(not(target_os = "macos"))]
    let _ = wv;
}

pub fn bring_to_front(wv: &WebView) {
    #[cfg(target_os = "macos")]
    mac::bring_to_front(wv);
    #[cfg(target_os = "linux")]
    {
        use gtk::prelude::WidgetExt;
        use wry::WebViewExtUnix;
        if let Some(window) = wv.webview().toplevel().and_then(|t| t.window()) {
            window.raise();
        }
    }
    #[cfg(target_os = "windows")]
    unsafe {
        use windows::Win32::Foundation::HWND;
        use windows::Win32::UI::WindowsAndMessaging::{SetWindowPos, HWND_TOP, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE};
        use wry::WebViewExtWindows;
        let mut hwnd = HWND::default();
        if wv.controller().ParentWindow(&mut hwnd).is_ok() {
            let _ = SetWindowPos(hwnd, Some(HWND_TOP), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        }
    }
}

/// Put a view back under the others (the sidebar's view, after it floated over the pages).
pub fn send_to_back(wv: &WebView) {
    #[cfg(target_os = "macos")]
    mac::send_to_back(wv);
    #[cfg(target_os = "windows")]
    unsafe {
        use windows::Win32::Foundation::HWND;
        use windows::Win32::UI::WindowsAndMessaging::{SetWindowPos, HWND_BOTTOM, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE};
        use wry::WebViewExtWindows;
        let mut hwnd = HWND::default();
        if wv.controller().ParentWindow(&mut hwnd).is_ok() {
            let _ = SetWindowPos(hwnd, Some(HWND_BOTTOM), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        }
    }
    #[cfg(target_os = "linux")]
    let _ = wv;
}

/// Moves a live page into another window, as it is (no reload). False where that can't be done here (Linux).
pub fn move_view_to(wv: &WebView, window: &tao::window::Window) -> bool {
    #[cfg(target_os = "macos")]
    {
        use tao::platform::macos::WindowExtMacOS;
        use wry::WebViewExtMacOS;
        return wv.reparent(window.ns_window() as _).is_ok();
    }
    #[cfg(target_os = "windows")]
    {
        use tao::platform::windows::WindowExtWindows;
        use wry::WebViewExtWindows;
        return wv.reparent(window.hwnd() as isize).is_ok();
    }
    #[cfg(target_os = "linux")]
    {
        let _ = (wv, window);
        false
    }
}

/// Which corners of a page to round: the ones that meet the browser's own UI, not the window edge.
#[derive(Clone, Copy, PartialEq)]
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub enum Corners {
    None,
    All,
    Left,
    Right,
    Top,
}

pub fn round_corners(wv: &WebView, radius: f64, corners: Corners) {
    #[cfg(target_os = "macos")]
    mac::round_corners(wv, radius, corners);
    #[cfg(not(target_os = "macos"))]
    let _ = (wv, radius, corners);
}

/// How a view stretches while the window is live-resized, in the same frame, before `layout` sets its exact bounds.
#[derive(Clone, Copy)]
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub enum Follow {
    Fill,
    Pane { first: bool, last: bool },
    Top,
    Bottom,
    TopRight,
    /// Full height and fixed width, against the left or right edge.
    Side { right: bool },
}

pub fn follow_window(wv: &WebView, follow: Follow) {
    #[cfg(target_os = "macos")]
    mac::follow_window(wv, follow);
    #[cfg(not(target_os = "macos"))]
    let _ = (wv, follow);
}

/// Points between the window's top and the top of its screen (below the menu bar on a Mac).
pub fn room_above(window: &tao::window::Window) -> f64 {
    #[cfg(target_os = "macos")]
    return mac::room_above(window);
    #[cfg(not(target_os = "macos"))]
    {
        let scale = window.scale_factor();
        let Ok(pos) = window.outer_position() else { return f64::MAX };
        let top = window.current_monitor().map(|m| m.position().to_logical::<f64>(m.scale_factor()).y).unwrap_or(0.0);
        pos.to_logical::<f64>(scale).y - top
    }
}

/// Move a window down so `need` logical pixels of its screen are free above it, shorter if it must be.
pub fn make_room_above(window: &tao::window::Window, need: f64) {
    #[cfg(target_os = "macos")]
    mac::make_room_above(window, need);
    #[cfg(not(target_os = "macos"))]
    {
        let short = need - room_above(window);
        let (Ok(pos), Some(m)) = (window.outer_position(), window.current_monitor()) else { return };
        if short <= 0.5 {
            return;
        }
        let scale = window.scale_factor();
        let pos = pos.to_logical::<f64>(scale);
        let screen = m.size().to_logical::<f64>(m.scale_factor()).height + m.position().to_logical::<f64>(m.scale_factor()).y;
        let size = window.outer_size().to_logical::<f64>(scale);
        let y = pos.y + short;
        if y + size.height > screen {
            let inner = window.inner_size().to_logical::<f64>(scale);
            window.set_inner_size(tao::dpi::LogicalSize::new(inner.width, (inner.height - (y + size.height - screen)).max(240.0)));
        }
        window.set_outer_position(tao::dpi::LogicalPosition::new(pos.x, y));
    }
}

/// Move a window's top edge up by `dy` logical pixels (down when negative), its bottom staying put; false when there's no
/// room on the screen above it. On macOS it glides there over `secs`; elsewhere it moves in one step.
pub fn grow_window_top(window: &tao::window::Window, dy: f64, secs: f64) -> bool {
    #[cfg(target_os = "macos")]
    return mac::grow_window_top(window, dy, secs);
    #[cfg(not(target_os = "macos"))]
    {
        let _ = secs;
        let scale = window.scale_factor();
        let (Ok(pos), size) = (window.outer_position(), window.inner_size()) else { return false };
        let pos = pos.to_logical::<f64>(scale);
        let size = size.to_logical::<f64>(scale);
        if dy > 0.0 {
            let top = window.current_monitor().map(|m| m.position().to_logical::<f64>(m.scale_factor()).y).unwrap_or(0.0);
            if pos.y - dy < top {
                return false;
            }
        }
        window.set_outer_position(tao::dpi::LogicalPosition::new(pos.x, pos.y - dy));
        window.set_inner_size(tao::dpi::LogicalSize::new(size.width, size.height + dy));
        true
    }
}

/// The window's title bar was double-clicked: zoom or minimize as the system is set to.
pub fn title_bar_double_click(window: &tao::window::Window) {
    #[cfg(target_os = "macos")]
    mac::title_bar_double_click(window);
    #[cfg(not(target_os = "macos"))]
    window.set_maximized(!window.is_maximized());
}

pub fn set_traffic_lights_hidden(window: &tao::window::Window, hidden: bool) {
    #[cfg(target_os = "macos")]
    mac::set_traffic_lights_hidden(window, hidden);
    #[cfg(not(target_os = "macos"))]
    let _ = (window, hidden);
}

/// Lines the window buttons up with a row whose centre is `centre` points from the top (macOS only).
pub fn place_traffic_lights(window: &tao::window::Window, centre: f64) {
    #[cfg(target_os = "macos")]
    mac::place_traffic_lights(window, centre);
    #[cfg(not(target_os = "macos"))]
    let _ = (window, centre);
}

/// Animate a child webview to new bounds. Returns false when the platform can't, so the caller sets them directly.
pub fn animate_bounds(wv: &WebView, x: f64, y: f64, w: f64, h: f64, secs: f64) -> bool {
    #[cfg(target_os = "macos")]
    return mac::animate_bounds(wv, x, y, w, h, secs);
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (wv, x, y, w, h, secs);
        false
    }
}

pub fn set_alpha(wv: &WebView, alpha: f64, secs: f64) {
    #[cfg(target_os = "macos")]
    mac::set_alpha(wv, alpha, secs);
    #[cfg(not(target_os = "macos"))]
    let _ = (wv, alpha, secs);
}

pub fn fade_in(wv: &WebView, secs: f64) {
    #[cfg(target_os = "macos")]
    mac::fade_in(wv, secs);
    #[cfg(not(target_os = "macos"))]
    let _ = (wv, secs);
}

/// Safari's user agent for this OS version, so sites serve their full modern pages.
pub fn safari_user_agent() -> String {
    static UA: std::sync::OnceLock<String> = std::sync::OnceLock::new();
    UA.get_or_init(|| {
        let version = safari_version().unwrap_or_else(|| "18.0".into());
        format!(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/{version} Safari/605.1.15"
        )
    })
    .clone()
}

/// Chrome's user agent for this system, with a version that keeps pace with Chrome's four-week releases.
pub fn chrome_user_agent() -> String {
    // Chrome 142 shipped 2025-10-28.
    let secs = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    let version = 142 + secs.saturating_sub(1_761_609_600) / (28 * 86_400);
    let system = if cfg!(target_os = "windows") {
        "Windows NT 10.0; Win64; x64"
    } else if cfg!(target_os = "linux") {
        "X11; Linux x86_64"
    } else {
        "Macintosh; Intel Mac OS X 10_15_7"
    };
    format!("Mozilla/5.0 ({system}) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/{version}.0.0.0 Safari/537.36")
}

fn safari_version() -> Option<String> {
    #[cfg(target_os = "macos")]
    {
        let v = plist::Value::from_file("/Applications/Safari.app/Contents/Info.plist").ok()?;
        let s = v.as_dictionary()?.get("CFBundleShortVersionString")?.as_string()?.to_string();
        let mut parts = s.split('.');
        let major = parts.next()?;
        Some(format!("{major}.{}", parts.next().unwrap_or("0")))
    }
    #[cfg(not(target_os = "macos"))]
    None
}

/// Screenshots on Windows, through WebView2's DevTools protocol (`Page.captureScreenshot`).
#[cfg(target_os = "windows")]
mod win {
    use serde_json::{json, Value};
    use std::{cell::RefCell, rc::Rc};
    use webview2_com::{CallDevToolsProtocolMethodCompletedHandler, Microsoft::Web::WebView2::Win32::ICoreWebView2};
    use windows::core::HSTRING;
    use wry::{WebView, WebViewExtWindows};

    type Done = Box<dyn FnOnce(Result<Vec<u8>, String>)>;

    /// Run one DevTools method; `done` gets its JSON result (also when the call can't start).
    fn cdp(wv: &ICoreWebView2, method: &str, params: Value, done: impl FnOnce(Result<Value, String>) + 'static) {
        let done = Rc::new(RefCell::new(Some(done)));
        let d = done.clone();
        let handler = CallDevToolsProtocolMethodCompletedHandler::create(Box::new(move |hr, json| {
            if let Some(done) = d.borrow_mut().take() {
                done(hr.map_err(|e| e.message()).and_then(|_| serde_json::from_str(&json).map_err(|e| e.to_string())));
            }
            Ok(())
        }));
        let r = unsafe { wv.CallDevToolsProtocolMethod(&HSTRING::from(method), &HSTRING::from(params.to_string()), &handler) };
        if let Err(e) = r {
            if let Some(done) = done.borrow_mut().take() {
                done(Err(e.message()));
            }
        }
    }

    /// The page printed to a PDF, backgrounds included.
    pub fn page_pdf(wv: &WebView, done: Done) {
        cdp(&wv.webview(), "Page.printToPDF", json!({ "printBackground": true }), move |r| {
            done(r.and_then(|v| v["data"].as_str().and_then(crate::mcp::unbase64).ok_or_else(|| "no PDF came back".to_string())))
        });
    }

    /// Measure the page, then capture the region `clip` picks from the layout metrics.
    fn capture(wv: &WebView, done: Done, clip: impl FnOnce(&Value) -> Value + 'static) {
        let w = wv.webview();
        let w2 = w.clone();
        cdp(&w, "Page.getLayoutMetrics", json!({}), move |m| {
            let m = match m {
                Ok(m) => m,
                Err(e) => return done(Err(format!("the page could not be measured: {e}"))),
            };
            cdp(&w2, "Page.captureScreenshot", clip(&m), move |r| {
                let png = r.and_then(|r| {
                    let b64 = r["data"].as_str().ok_or("no picture came back")?.to_string();
                    crate::mcp::unbase64(&b64).ok_or_else(|| "the picture came back damaged".to_string())
                });
                done(png.map_err(|e| format!("the page could not be captured: {e}")))
            });
        });
    }

    pub fn snapshot(wv: &WebView, width: f64, done: Done) {
        capture(wv, done, move |m| {
            let v = &m["cssVisualViewport"];
            let vw = v["clientWidth"].as_f64().unwrap_or(1.0).max(1.0);
            json!({ "format": "png", "clip": { "x": v["pageX"].as_f64().unwrap_or(0.0), "y": v["pageY"].as_f64().unwrap_or(0.0),
                "width": vw, "height": v["clientHeight"].as_f64().unwrap_or(1.0), "scale": (width / vw).clamp(0.1, 4.0) } })
        });
    }

    /// Moves, presses and lets go through DevTools, which the page gets as the user's own input (isTrusted).
    pub fn real_click(wv: &WebView, x: f64, y: f64, right: bool, clicks: isize, done: Box<dyn FnOnce(Result<(), String>)>) {
        let button = if right { "right" } else { "left" };
        let mut steps = vec![json!({ "type": "mouseMoved", "x": x, "y": y })];
        for n in 1..=clicks {
            for kind in ["mousePressed", "mouseReleased"] {
                steps.push(json!({ "type": kind, "x": x, "y": y, "button": button, "buttons": if kind == "mousePressed" { if right { 2 } else { 1 } } else { 0 }, "clickCount": n }));
            }
        }
        fn send(wv: ICoreWebView2, mut steps: std::collections::VecDeque<Value>, done: Box<dyn FnOnce(Result<(), String>)>) {
            let Some(step) = steps.pop_front() else { return done(Ok(())) };
            let w = wv.clone();
            cdp(&wv, "Input.dispatchMouseEvent", step, move |r| match r {
                Ok(_) => send(w, steps, done),
                Err(e) => done(Err(format!("the click couldn't be sent: {e}"))),
            });
        }
        send(wv.webview(), steps.into(), done);
    }

    /// Drawn at up to 2 pixels a CSS pixel, fewer for very long pages, to stay near 30 million pixels (like macOS).
    pub fn snapshot_full(wv: &WebView, done: Done) {
        capture(wv, done, |m| {
            let c = &m["cssContentSize"];
            let (w, h) = (c["width"].as_f64().unwrap_or(1.0).max(1.0), c["height"].as_f64().unwrap_or(1.0).max(1.0));
            // contentSize is in device pixels, so this is the screen's scale; the capture multiplies by it.
            let dpr = (m["contentSize"]["width"].as_f64().unwrap_or(w) / w).max(1.0);
            let scale = (30_000_000.0 / (w * h)).sqrt().clamp(0.25, 2.0) / dpr;
            json!({ "format": "png", "captureBeyondViewport": true,
                "clip": { "x": 0, "y": 0, "width": w, "height": h, "scale": scale } })
        });
    }

    /// The tab's pages before the one showing (after it, `forward`), nearest first: (title, address).
    pub fn history_items(wv: &WebView, forward: bool, at_most: usize, done: Box<dyn FnOnce(Vec<(String, String)>)>) {
        cdp(&wv.webview(), "Page.getNavigationHistory", json!({}), move |r| {
            let Ok(h) = r else { return done(Vec::new()) };
            let now = h["currentIndex"].as_i64().unwrap_or(0);
            let list = h["entries"].as_array().cloned().unwrap_or_default();
            let at = |i: i64| usize::try_from(i).ok().and_then(|i| list.get(i));
            let step = if forward { 1 } else { -1 };
            let items = (1..=at_most as i64).map_while(|n| at(now + step * n)).map(|e| (e["title"].as_str().unwrap_or("").to_string(), e["url"].as_str().unwrap_or("").to_string()));
            done(items.collect())
        });
    }

    /// Go `steps` pages back (negative) or forward through the tab's history.
    pub fn go_history(wv: &WebView, steps: isize) {
        let w = wv.webview();
        let w2 = w.clone();
        cdp(&w, "Page.getNavigationHistory", json!({}), move |r| {
            let Ok(h) = r else { return };
            let i = h["currentIndex"].as_i64().unwrap_or(0) + steps as i64;
            let Some(id) = usize::try_from(i).ok().and_then(|i| h["entries"].get(i)).and_then(|e| e["id"].as_i64()) else { return };
            cdp(&w2, "Page.navigateToHistoryEntry", json!({ "entryId": id }), |_| {});
        });
    }
}

/// Screenshots on Linux, through WebKitGTK's snapshot.
#[cfg(target_os = "linux")]
mod gtk_shot {
    use webkit2gtk::{SnapshotOptions, SnapshotRegion, WebViewExt};
    use wry::{WebView, WebViewExtUnix};

    /// PNG of `region`, scaled down to `width` pixels wide when it's wider.
    pub fn snapshot(wv: &WebView, region: SnapshotRegion, width: Option<f64>, done: impl FnOnce(Result<Vec<u8>, String>) + 'static) {
        wv.webview().snapshot(region, SnapshotOptions::NONE, None::<&webkit2gtk::gio::Cancellable>, move |r| {
            done(r.map_err(|e| format!("the page could not be captured: {e}")).and_then(|s| png(s, width)))
        });
    }

    fn png(s: cairo::Surface, width: Option<f64>) -> Result<Vec<u8>, String> {
        let img = cairo::ImageSurface::try_from(s).map_err(|_| "the picture came back in an unexpected format".to_string())?;
        let mut out = Vec::new();
        match width {
            Some(want) if want >= 1.0 && (want as i32) < img.width() => {
                let k = want / img.width() as f64;
                let h = (img.height() as f64 * k).round().max(1.0) as i32;
                let small = cairo::ImageSurface::create(cairo::Format::ARgb32, want.round() as i32, h).map_err(|e| e.to_string())?;
                let cr = cairo::Context::new(&small).map_err(|e| e.to_string())?;
                cr.scale(k, k);
                cr.set_source_surface(&img, 0.0, 0.0).map_err(|e| e.to_string())?;
                cr.paint().map_err(|e| e.to_string())?;
                drop(cr);
                small.write_to_png(&mut out)
            }
            _ => img.write_to_png(&mut out),
        }
        .map_err(|e| format!("PNG encoding failed: {e}"))?;
        Ok(out)
    }
}

/// PNG of the visible page, `width` points wide. Calls `done` later on the main thread.
pub fn snapshot(wv: &WebView, width: f64, done: impl FnOnce(Result<Vec<u8>, String>) + 'static) {
    #[cfg(target_os = "macos")]
    mac::snapshot(wv, width, done);
    #[cfg(target_os = "windows")]
    win::snapshot(wv, width, Box::new(done));
    #[cfg(target_os = "linux")]
    gtk_shot::snapshot(wv, webkit2gtk::SnapshotRegion::Visible, Some(width), done);
    #[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
    {
        let _ = (wv, width);
        done(Err("screenshots aren't supported on this system".into()));
    }
}

/// PNG of the whole page, top to bottom. Calls `done` later on the main thread.
pub fn snapshot_full(wv: &WebView, done: impl FnOnce(Result<Vec<u8>, String>) + 'static) {
    #[cfg(target_os = "macos")]
    mac::snapshot_full(wv, done);
    #[cfg(target_os = "windows")]
    win::snapshot_full(wv, Box::new(done));
    #[cfg(target_os = "linux")]
    gtk_shot::snapshot(wv, webkit2gtk::SnapshotRegion::FullDocument, None, done);
    #[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
    {
        let _ = wv;
        done(Err("full-page screenshots aren't supported on this system".into()));
    }
}

/// The page as a PDF: one long page on macOS, printed pages on Windows. Calls `done` later on the main thread.
pub fn page_pdf(wv: &WebView, done: impl FnOnce(Result<Vec<u8>, String>) + 'static) {
    #[cfg(target_os = "macos")]
    mac::page_pdf(wv, done);
    #[cfg(target_os = "windows")]
    win::page_pdf(wv, Box::new(done));
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        let _ = wv;
        done(Err("saving a page as a PDF isn't available on this system yet (macOS and Windows only)".into()));
    }
}

/// Remove one site's cookies, caches and storage from the webview's profile; `done` gets the number of records removed.
pub fn clear_site_data(wv: &WebView, host: &str, done: impl FnOnce(usize) + 'static) {
    #[cfg(target_os = "macos")]
    if crate::chromium_view::shows(wv) {
        mac::clear_site_data(wv, host, |_| ()); // what WebKit kept from before
        return crate::chromium_view::clear_site(wv, host, move |ok| done(ok as usize));
    }
    #[cfg(target_os = "macos")]
    mac::clear_site_data(wv, host, done);
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (wv, host);
        done(0);
    }
}

/// Reload the page from the server, skipping the cache (a hard reload).
pub fn hard_reload(wv: &WebView) {
    #[cfg(target_os = "macos")]
    mac::hard_reload(wv);
    #[cfg(target_os = "linux")]
    {
        use webkit2gtk::WebViewExt;
        use wry::WebViewExtUnix;
        wv.webview().reload_bypass_cache();
    }
    #[cfg(target_os = "windows")]
    unsafe {
        use webview2_com::CallDevToolsProtocolMethodCompletedHandler;
        use windows::core::w;
        use wry::WebViewExtWindows;
        let handler = CallDevToolsProtocolMethodCompletedHandler::create(Box::new(|_, _| Ok(())));
        let sent = wv.controller().CoreWebView2().and_then(|p| p.CallDevToolsProtocolMethod(w!("Page.reload"), w!("{\"ignoreCache\":true}"), &handler));
        if let Err(e) = sent {
            crate::log::line("reload", format!("hard reload failed, reloading normally: {e}"));
            let _ = wv.reload();
        }
    }
}

/// Stop loading, a page on its way in included (it can be loading in another web process, out of `window.stop()`'s reach).
pub fn stop_loading(wv: &WebView) {
    #[cfg(target_os = "macos")]
    mac::stop_loading(wv);
    #[cfg(target_os = "linux")]
    {
        use webkit2gtk::WebViewExt;
        use wry::WebViewExtUnix;
        wv.webview().stop_loading();
    }
    #[cfg(target_os = "windows")]
    unsafe {
        use wry::WebViewExtWindows;
        if let Err(e) = wv.controller().CoreWebView2().and_then(|p| p.Stop()) {
            crate::log::line("page", format!("couldn't stop loading: {e}"));
        }
    }
}

/// Clear every site's cache from the webview's profile, and with `cookies` its cookies and storage as well (signs
/// you out everywhere). `done` gets whether it worked.
#[cfg(target_os = "macos")]
pub use mac::clear_all_profiles;

pub fn clear_browsing_data(wv: &WebView, cookies: bool, done: impl FnOnce(bool) + Send + 'static) {
    #[cfg(target_os = "macos")]
    mac::clear_browsing_data(wv, cookies, done);
    #[cfg(target_os = "linux")]
    {
        use webkit2gtk::{WebViewExt, WebsiteDataManagerExtManual, WebsiteDataTypes};
        use wry::WebViewExtUnix;
        let types = if cookies {
            WebsiteDataTypes::ALL
        } else {
            WebsiteDataTypes::DISK_CACHE | WebsiteDataTypes::MEMORY_CACHE | WebsiteDataTypes::OFFLINE_APPLICATION_CACHE
        };
        match wv.webview().website_data_manager() {
            Some(m) => m.clear(types, webkit2gtk::glib::TimeSpan(0), None::<&webkit2gtk::gio::Cancellable>, move |r| done(r.is_ok())),
            None => done(false),
        }
    }
    #[cfg(target_os = "windows")]
    unsafe {
        use webview2_com::ClearBrowsingDataCompletedHandler;
        use webview2_com::Microsoft::Web::WebView2::Win32::{
            ICoreWebView2Profile2, ICoreWebView2_13, COREWEBVIEW2_BROWSING_DATA_KINDS_CACHE_STORAGE, COREWEBVIEW2_BROWSING_DATA_KINDS_DISK_CACHE,
        };
        use windows::core::Interface;
        use wry::WebViewExtWindows;
        let done = std::sync::Arc::new(std::sync::Mutex::new(Some(done)));
        let later = done.clone();
        let handler = ClearBrowsingDataCompletedHandler::create(Box::new(move |hr| {
            if let Some(d) = later.lock().ok().and_then(|mut d| d.take()) {
                d(hr.is_ok());
            }
            Ok(())
        }));
        let profile = wv.controller().CoreWebView2().and_then(|p| p.cast::<ICoreWebView2_13>()).and_then(|p| p.Profile()).and_then(|p| p.cast::<ICoreWebView2Profile2>());
        let sent = profile.and_then(|p| {
            if cookies {
                p.ClearBrowsingDataAll(&handler)
            } else {
                p.ClearBrowsingData(COREWEBVIEW2_BROWSING_DATA_KINDS_DISK_CACHE | COREWEBVIEW2_BROWSING_DATA_KINDS_CACHE_STORAGE, &handler)
            }
        });
        if let Err(e) = sent {
            crate::log::line("privacy", format!("couldn't clear browsing data: {e}"));
            if let Some(d) = done.lock().ok().and_then(|mut d| d.take()) {
                d(false);
            }
        }
    }
}

/// Make Valerie the app that opens Markdown files. Needs the bundled Valerie.app, which says it can open them.
pub fn set_default_markdown_app() -> Result<(), String> {
    #[cfg(target_os = "macos")]
    unsafe {
        use objc2::runtime::AnyObject;
        use objc2::{class, msg_send};
        #[link(name = "CoreServices", kind = "framework")]
        extern "C" {
            fn LSSetDefaultRoleHandlerForContentType(content_type: *const AnyObject, role: u32, bundle_id: *const AnyObject) -> i32;
        }
        let bundle: *mut AnyObject = msg_send![class!(NSBundle), mainBundle];
        let id: *mut AnyObject = msg_send![bundle, bundleIdentifier];
        if id.is_null() {
            return Err("run Valerie.app (scripts/bundle-macos.sh) to open Markdown files with it".into());
        }
        let kind = objc2_foundation::NSString::from_str("net.daringfireball.markdown");
        // kLSRolesAll: viewing and editing.
        match LSSetDefaultRoleHandlerForContentType(&*kind as *const _ as *const AnyObject, 0xFFFF_FFFF, id) {
            0 => Ok(()),
            status => Err(format!("macOS refused ({status})")),
        }
    }
    #[cfg(not(target_os = "macos"))]
    Err("choose Valerie for .md files in your system settings".into())
}

/// Ask macOS to make Valerie the default browser (macOS shows its own confirmation). Needs the bundled Valerie.app.
pub fn set_default_browser() -> Result<(), String> {
    #[cfg(target_os = "macos")]
    unsafe {
        use objc2::runtime::AnyObject;
        use objc2::{class, msg_send};
        #[link(name = "CoreServices", kind = "framework")]
        extern "C" {
            fn LSSetDefaultHandlerForURLScheme(scheme: *const AnyObject, bundle_id: *const AnyObject) -> i32;
        }
        let bundle: *mut AnyObject = msg_send![class!(NSBundle), mainBundle];
        let id: *mut AnyObject = msg_send![bundle, bundleIdentifier];
        if id.is_null() {
            return Err("run Valerie.app (scripts/bundle-macos.sh) to make it the default browser".into());
        }
        for scheme in ["http", "https"] {
            let s = objc2_foundation::NSString::from_str(scheme);
            let status = LSSetDefaultHandlerForURLScheme(&*s as *const _ as *const AnyObject, id);
            if status != 0 {
                return Err(format!("macOS refused ({status})"));
            }
        }
        Ok(())
    }
    #[cfg(not(target_os = "macos"))]
    Err("set Valerie as the default browser in your system settings".into())
}

/// Outline a webview (the focused split-view pane); width 0 removes the outline.
pub fn set_border(wv: &WebView, width: f64, rgba: [f64; 4]) {
    #[cfg(target_os = "macos")]
    mac::set_border(wv, width, rgba);
    #[cfg(not(target_os = "macos"))]
    let _ = (wv, width, rgba);
}

/// Put a PNG image on the clipboard. Returns false where that isn't supported.
pub fn copy_png(png: &[u8]) -> bool {
    #[cfg(target_os = "macos")]
    return mac::copy_png(png);
    #[cfg(not(target_os = "macos"))]
    {
        let Ok(img) = image::load_from_memory_with_format(png, image::ImageFormat::Png) else { return false };
        let img = img.to_rgba8();
        let data = arboard::ImageData { width: img.width() as usize, height: img.height() as usize, bytes: img.into_raw().into() };
        match arboard::Clipboard::new().and_then(|mut c| c.set_image(data)) {
            Ok(()) => true,
            Err(e) => {
                crate::log::line("capture", format!("copying the picture failed: {e}"));
                false
            }
        }
    }
}

/// Put a picture from the web (any format the system reads) on the clipboard; off macOS only PNG works.
pub fn copy_image(bytes: &[u8]) -> bool {
    #[cfg(target_os = "macos")]
    return mac::copy_image(bytes);
    #[cfg(not(target_os = "macos"))]
    copy_png(bytes)
}

/// The tab's pages before the one showing and after it, nearest first: (title, address).
#[cfg(target_os = "macos")]
pub fn pages_around(wv: &WebView) -> [Vec<(String, String)>; 2] {
    [false, true].map(|forward| mac::history_items(wv, forward, 50))
}

/// The tab's pages before the one showing (after it, `forward`), nearest first, at most `at_most`: (title, address).
/// Calls `done` on the main thread, later on Windows.
pub fn history_items(wv: &WebView, forward: bool, at_most: usize, done: impl FnOnce(Vec<(String, String)>) + 'static) {
    #[cfg(target_os = "macos")]
    done(mac::history_items(wv, forward, at_most));
    #[cfg(target_os = "windows")]
    win::history_items(wv, forward, at_most, Box::new(done));
    #[cfg(target_os = "linux")]
    {
        use webkit2gtk::{BackForwardListExt, BackForwardListItemExt, WebViewExt};
        use wry::WebViewExtUnix;
        let mut out = Vec::new();
        if let Some(list) = wv.webview().back_forward_list() {
            for i in 1..=at_most as i32 {
                let Some(item) = list.nth_item(if forward { i } else { -i }) else { break };
                out.push((item.title().map(|s| s.to_string()).unwrap_or_default(), item.uri().map(|s| s.to_string()).unwrap_or_default()));
            }
        }
        done(out);
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
    {
        let _ = (wv, forward, at_most);
        done(Vec::new());
    }
}

/// Go `steps` pages back (negative) or forward through the tab's history (one entry of `history_items`).
pub fn go_history(wv: &WebView, steps: isize) {
    #[cfg(target_os = "macos")]
    if !mac::go_history(wv, steps) {
        crate::log::line("page", format!("no page {steps} steps away in this tab's history"));
    }
    #[cfg(target_os = "windows")]
    win::go_history(wv, steps);
    #[cfg(target_os = "linux")]
    {
        use webkit2gtk::{BackForwardListExt, WebViewExt};
        use wry::WebViewExtUnix;
        let v = wv.webview();
        match v.back_forward_list().and_then(|l| l.nth_item(steps as i32)) {
            Some(item) => v.go_to_back_forward_list_item(&item),
            None => crate::log::line("page", format!("no page {steps} steps away in this tab's history")),
        }
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux")))]
    let _ = (wv, steps);
}

/// Local date and time for file names, like "2026-10-15 at 14.03.22".
pub fn local_timestamp() -> String {
    match local_time(crate::state::now()) {
        Some(t) => format!("{:04}-{:02}-{:02} at {:02}.{:02}.{:02}", t.year, t.month, t.day, t.hour, t.min, t.sec),
        None => crate::state::now().to_string(),
    }
}

/// Make `alert()`, `confirm()` and `prompt()` in web pages show real dialogs (pass any webview Valerie made).
#[cfg(target_os = "macos")]
pub use mac::{address, agent_at_work, answered, is_loading, leaving, status, forget_page_history, give_keys, hold_keys, jpeg, later, leave_freely, leaves_at_once, may_close, mute, next_popup_id, note_popup, on_main, on_popup_navigation, out_of_view, page_history, page_says, page_sheet, passkey_panel, popup, popup_at, popup_window, restore_page_history, resubmitting, showing, HOLD_PLAYERS, PasskeyPanel, PopupPage};
#[cfg(not(target_os = "macos"))]
pub fn page_history(_wv: &wry::WebView) -> Option<Vec<u8>> {
    None
}
#[cfg(not(target_os = "macos"))]
pub fn restore_page_history(_wv: &wry::WebView, _history: &[u8]) -> bool {
    false
}
#[cfg(target_os = "macos")]
pub use mac::PageView;
#[cfg(not(target_os = "macos"))]
pub fn forget_page_history(_wv: &wry::WebView) {}
#[cfg(not(target_os = "macos"))]
pub fn may_close(_wv: &wry::WebView, _then: impl FnOnce(bool) + 'static) -> bool {
    true
}
#[cfg(not(target_os = "macos"))]
pub fn leave_freely(_wv: &wry::WebView) {}
/// pages.stop_repeated_dialogs
pub static STOP_REPEATED_DIALOGS: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(true);
/// pages.ask_before_leaving
pub static ASK_BEFORE_LEAVING: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(true);
#[cfg(not(target_os = "macos"))]
pub fn mute(_wv: &wry::WebView, _on: bool) -> bool {
    false
}
#[cfg(not(target_os = "macos"))]
pub fn hold_keys() {}
#[cfg(not(target_os = "macos"))]
pub fn give_keys(_drop_them: bool) {}
#[cfg(not(target_os = "macos"))]
pub fn jpeg(_png: &[u8]) -> Option<Vec<u8>> {
    None
}

/// Show the windows of another running copy of Valerie.
pub fn bring_forward(pid: u32) {
    #[cfg(target_os = "macos")]
    unsafe {
        use objc2::{class, msg_send, runtime::AnyObject};
        let app: *mut AnyObject = msg_send![class!(NSRunningApplication), runningApplicationWithProcessIdentifier: pid as i32];
        if !app.is_null() && test_windows().is_none() {
            // NSApplicationActivateAllWindows
            let _: bool = msg_send![app, activateWithOptions: 1usize];
        }
    }
    #[cfg(not(target_os = "macos"))]
    let _ = pid;
}

#[cfg(not(target_os = "macos"))]
pub struct PasskeyPanel;

#[cfg(not(target_os = "macos"))]
impl PasskeyPanel {
    pub fn show(&self, _code: Option<&[u8]>, _words: &str) {}
}

#[cfg(not(target_os = "macos"))]
pub fn passkey_panel<V>(_: &V, _title: &str, _body: &str, _buttons: &[&str], _done: impl FnOnce(usize) + 'static) -> PasskeyPanel {
    PasskeyPanel
}

/// Pop-up windows count from here, far above any tab's id, so agents can use either as `tab`.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
const FIRST_POPUP_ID: u64 = 900_000_001;

/// Windows and Linux: pop-up windows there can't be reached yet.
#[cfg(not(target_os = "macos"))]
pub enum PopupPage {}

#[cfg(not(target_os = "macos"))]
pub fn popup(_id: u64) -> Option<PopupPage> {
    None
}

#[cfg(not(target_os = "macos"))]
impl PopupPage {
    pub fn url(&self) -> Option<String> { match *self {} }
    pub fn title(&self) -> String { match *self {} }
    pub fn eval(&self, _js: &str, _done: impl FnOnce(Option<String>) + 'static) { match *self {} }
    pub fn raise(&self) { match *self {} }
    pub fn close(&self) { match *self {} }
    pub fn real_click(&self, _x: f64, _y: f64, _right: bool, _clicks: isize) -> Result<(), String> { match *self {} }
    pub fn take_press(&self) -> bool { match *self {} }
    pub fn snapshot(&self, _width: f64, _done: impl FnOnce(Result<Vec<u8>, String>) + 'static) { match *self {} }
    pub fn snapshot_full(&self, _done: impl FnOnce(Result<Vec<u8>, String>) + 'static) { match *self {} }
    pub fn page_pdf(&self, _done: impl FnOnce(Result<Vec<u8>, String>) + 'static) { match *self {} }
}

/// A test copy of Valerie keeps out of the way (`scripts/test-copy.sh`): it never takes focus, and its windows open on
/// a display other than the main one, if there is one.
pub fn test_windows() -> Option<String> {
    std::env::var("VALERIE_TEST_WINDOWS").ok().filter(|v| !v.is_empty())
}

/// A test copy's window on a Mac someone is using.
pub fn unseen_test_window(window: &tao::window::Window) {
    #[cfg(target_os = "macos")]
    {
        use tao::platform::macos::WindowExtMacOS;
        mac::see_through(window.ns_window().cast());
    }
    #[cfg(not(target_os = "macos"))]
    let _ = window;
}


pub fn install_page_dialogs(wv: &WebView) {
    #[cfg(target_os = "macos")]
    {
        mac::install_page_dialogs(wv);
        mac::cursor_from_top_view_only(wv);
        mac::install_load_failures(wv);
        mac::install_webcrypto_key(wv);
    }
    #[cfg(not(target_os = "macos"))]
    let _ = wv;
}

/// Open the print dialog for a page.
pub fn print(wv: &WebView) {
    #[cfg(target_os = "macos")]
    mac::print(wv);
    #[cfg(not(target_os = "macos"))]
    let _ = wv.evaluate_script("window.print()");
}

/// One notification. `action` is JSON Valerie gets back when it's clicked.
pub struct Note<'a> {
    pub title: &'a str,
    pub subtitle: &'a str,
    pub body: &'a str,
    pub action: Option<String>,
    pub sound: bool,
}

/// Whether a page's full screen is Valerie's quick kind (setting pages.quick_full_screen).
/// `pages.error_page` and `pages.http_sign_in`, for the native code that has no way to the settings.
pub static ERROR_PAGE: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(true);
/// `passwords.webcrypto_key: keychain`: read WebKit's own Keychain item (once a run) instead of Valerie's file.
pub static WEBCRYPTO_IN_KEYCHAIN: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// The key sites' saved keys are sealed with, kept for the run. Normally a file in Valerie's data folder only this
/// user can read; the first time, it's copied from WebKit's Keychain item (the last time the Mac asks) so keys sites
/// already saved still open. A test copy never touches the Keychain.
#[cfg(target_os = "macos")]
fn webcrypto_key() -> Option<Vec<u8>> {
    use std::sync::atomic::Ordering::Relaxed;
    static KEY: std::sync::Mutex<Option<Vec<u8>>> = std::sync::Mutex::new(None);
    let mut held = KEY.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(k) = held.as_ref() {
        return Some(k.clone());
    }
    let test_copy = std::env::var_os("VALERIE_DATA_DIR").is_some();
    let path = crate::config::data_dir().join("webcrypto-key");
    let from_file = || std::fs::read_to_string(&path).ok().and_then(|s| crate::crypt::unhex(s.trim()).ok()).filter(|k| !k.is_empty());
    let key = if WEBCRYPTO_IN_KEYCHAIN.load(Relaxed) && !test_copy {
        mac::webkit_keychain_key().or_else(from_file)
    } else {
        from_file()
    };
    let key = match key {
        Some(k) => k,
        None => {
            let old = if test_copy || WEBCRYPTO_IN_KEYCHAIN.load(Relaxed) { None } else { mac::webkit_keychain_key() };
            crate::log::line("webcrypto", if old.is_some() { "moved WebKit's site key out of the Keychain" } else { "made a new site key" });
            let k = old.unwrap_or_else(|| crate::crypt::random::<16>().to_vec());
            let saved = (|| -> std::io::Result<()> {
                std::fs::create_dir_all(path.parent().unwrap_or(&path))?;
                std::fs::write(&path, crate::crypt::hex(&k))?;
                use std::os::unix::fs::PermissionsExt;
                std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600))
            })();
            if let Err(e) = saved {
                crate::log::line("webcrypto", format!("couldn't save the site key: {e}"));
            }
            k
        }
    };
    *held = Some(key.clone());
    Some(key)
}
/// `pages.wait_for_local_server`: a localhost page opens by itself once its server runs.
pub static WAIT_FOR_LOCAL_SERVER: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(true);
pub static HTTP_SIGN_IN: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(true);
/// `pages.client_certificates`.
pub static CLIENT_CERTIFICATES: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(true);
/// `pages.offline_game`: the offline page has a hand of blackjack to play while you wait.
pub static OFFLINE_GAME: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(true);
/// `pages.site_print`: a page's own Print button (window.print()) opens the print panel on the Mac.
pub static SITE_PRINT: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(true);
/// `pages.visit_anyway`: a certificate error page offers to go on, confirmed in a native dialog.
pub static VISIT_ANYWAY: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(true);

/// Certificates the user chose to trust on a certificate error page: (host, SHA-256 of the leaf certificate, hex).
/// Kept in memory until Valerie quits, never written to disk.
static CERT_EXCEPTIONS: std::sync::Mutex<std::collections::BTreeSet<(String, String)>> = std::sync::Mutex::new(std::collections::BTreeSet::new());

#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
fn trust_certificate(host: &str, cert: &str) {
    if let Ok(mut set) = CERT_EXCEPTIONS.lock() {
        set.insert((host.to_lowercase(), cert.to_string()));
    }
}

/// Whether a server-trust challenge from `host` showing the leaf certificate `cert` is answered "trust it": only for
/// that exact host and certificate, after the user confirmed it.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
fn certificate_trusted(host: &str, cert: &str) -> bool {
    !host.is_empty() && !cert.is_empty() && CERT_EXCEPTIONS.lock().is_ok_and(|set| set.contains(&(host.to_lowercase(), cert.to_string())))
}

/// The page asked to visit its site despite the certificate error (its "Visit anyway"). The page only asks: the host
/// and certificate come from what Valerie saw when this view's load failed, and the user confirms in a dialog.
pub fn visit_anyway(wv: &WebView) {
    #[cfg(target_os = "macos")]
    mac::visit_anyway(wv);
    #[cfg(not(target_os = "macos"))]
    let _ = wv;
}

/// The "Advanced" part of a certificate error page, with "Visit anyway" (pages.visit_anyway). The button only asks
/// Valerie, which confirms in a dialog of its own.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub fn visit_anyway_html(address: &str) -> String {
    let host = host_of(address).replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;");
    format!(
        r#"<details style="margin-top:24px"><summary style="cursor:pointer;opacity:.7;font-size:13px">Advanced</summary><p style="margin:10px 0 14px;font-size:13px">If you know why {host}'s certificate can't be checked (a device on your own network, a test server), you can visit it anyway. Anyone between you and the site could then read or change what you send.</p><button id="visit-anyway" style="background:transparent;color:inherit;box-shadow:inset 0 0 0 1px currentColor">Visit {host} Anyway…</button></details>
<script>document.getElementById("visit-anyway").onclick=()=>{{try{{window.webkit.messageHandlers.ipc.postMessage('{{"t":"cert_visit"}}')}}catch(e){{}}}}</script>"#
    )
}

#[cfg(test)]
mod cert_exception_tests {
    #[test]
    fn exception_covers_only_that_host_and_certificate() {
        let (host, cert) = ("self-signed.test.invalid", "ab".repeat(32));
        assert!(!super::certificate_trusted(host, &cert));
        super::trust_certificate("Self-Signed.test.invalid", &cert);
        assert!(super::certificate_trusted(host, &cert));
        assert!(!super::certificate_trusted(host, &"cd".repeat(32)), "another certificate for the same host");
        assert!(!super::certificate_trusted("other.test.invalid", &cert), "the same certificate on another host");
        assert!(!super::certificate_trusted("", "") && !super::certificate_trusted(host, ""));
    }

    #[test]
    fn visit_anyway_html_escapes_and_only_asks() {
        let h = super::visit_anyway_html("https://ex<a>mple.com/x?token=1");
        assert!(h.contains("ex&lt;a&gt;mple.com") && !h.contains("token") && h.contains(r#"{"t":"cert_visit"}"#));
    }
}

/// "example.com" from "https://example.com:8080/a?b" (never the path or query: they can hold tokens).
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub fn host_of(address: &str) -> String {
    let rest = address.split_once("://").map_or(address, |(_, r)| r);
    let host = rest.split(['/', '?', '#']).next().unwrap_or("");
    let host = host.rsplit_once('@').map_or(host, |(_, h)| h);
    host.split(':').next().unwrap_or("").trim_start_matches("www.").to_string()
}

/// `pages.offline_game_pick`: the game the offline page opens on ("random" or a game's name).
pub static OFFLINE_GAME_PICK: std::sync::RwLock<String> = std::sync::RwLock::new(String::new());

/// `pages.game_help`: the games have a ? that shows each one's rules.
pub static GAME_HELP: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(true);

/// The games under "You're offline" (pages.offline_game); the same games as valerie://page/casino.
const OFFLINE_CASINO: &str = concat!(
    r#"<section style="margin-top:36px"><style>#casino{display:block;width:100%;max-width:420px;aspect-ratio:210/148;image-rendering:pixelated;cursor:pointer;touch-action:manipulation}#casino:focus-visible{outline:2px solid Highlight;outline-offset:4px}#casino-msg{position:absolute;width:1px;height:1px;overflow:hidden;clip-path:inset(50%);white-space:nowrap}</style>"#,
    r#"<canvas id="casino" tabindex="0" role="img" aria-label="Games: blackjack, poker, baccarat, roulette, slots, hearts, spades, bridge and German Whist. Left and right arrows switch games, or pick a card during a card game; Space plays; the question mark in the corner shows how to play."></canvas><p id="casino-msg" role="status"></p><script>"#,
    include_str!("../ui/casino.js"),
    "</script></section>"
);

/// WebKit's "not allowed to use restricted network port".
pub const PORT_KEPT_SHUT: isize = 103;

/// The page shown in place of a site that didn't load. `code` is the system's (NSURLError…), `why` its own words.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub fn error_page_html(address: &str, code: isize, why: &str, game: bool) -> String {
    let esc = |s: &str| s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;");
    let host = esc(&host_of(address));
    let waits = code == -1004 && crate::projects::is_local(address) && WAIT_FOR_LOCAL_SERVER.load(std::sync::atomic::Ordering::Relaxed);
    let (title, body) = match code {
        -1009 => ("You're offline".to_string(), "Connect to the internet and this page loads by itself."),
        -1003 | -1006 => (format!("Can't find {host}"), "Check the address for a typo. If it's right, the site may be down, or your connection may be blocking it."),
        -1004 if waits => (format!("Nothing is running on {}", esc(&local_address(address))), "This page opens by itself when the server starts."),
        -1004 => (format!("{host} refused to connect"), "The site may be down, or nothing is answering at this address."),
        -1001 => (format!("{host} took too long to answer"), "The site may be busy, or your connection slow."),
        -1005 => ("The connection was lost".to_string(), "It dropped while the page was loading."),
        PORT_KEPT_SHUT => ("Browsers don't open this port".to_string(), "Some ports belong to other services, so browsers refuse them, whatever runs there. If it's your own server, start it on another port, such as 3000 or 8080."),
        -1007 => (format!("{host} redirected too many times"), "Clearing this site's cookies often fixes it."),
        -1206..=-1200 => (format!("The connection to {host} isn't private"), "The site's security certificate couldn't be checked, so someone could be reading what you send. It wasn't opened."),
        _ => ("This page didn't load".to_string(), ""),
    };
    // Only when the secure port is shut: a site that still answers on plain http.
    let plain = match address.strip_prefix("https://") {
        Some(rest) if code == -1004 => format!(r#"<a href="http://{}">Try without https</a>"#, esc(rest)),
        _ => String::new(),
    };
    let game = if game && code == -1009 {
        let pick = OFFLINE_GAME_PICK.read().map(|p| p.to_lowercase()).unwrap_or_default();
        let pick = if pick.is_empty() || !pick.bytes().all(|b| b.is_ascii_lowercase() || b == b'_') { "random".to_string() } else { pick };
        let help = GAME_HELP.load(std::sync::atomic::Ordering::Relaxed);
        format!(r#"<script>window.casinoStart="{pick}";window.casinoHelp={help}</script>{OFFLINE_CASINO}"#)
    } else {
        String::new()
    };
    // Not focused when there's a game: Space deals a hand instead of reloading.
    let focus = if game.is_empty() { " autofocus" } else { "" };
    format!(
        r#"<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><meta name="color-scheme" content="light dark"><meta name="valerie-load-error" content="{code}"><title>{host}</title><style>
html{{height:100%}}body{{margin:0;min-height:100%;display:grid;place-items:center;font:15px/1.5 -apple-system,system-ui,sans-serif;background:Canvas;color:CanvasText;-webkit-font-smoothing:antialiased}}
main{{max-width:420px;padding:32px;margin-top:-8vh}}
h1{{font-size:22px;line-height:1.25;font-weight:600;letter-spacing:-.01em;margin:0 0 8px;text-wrap:balance;overflow-wrap:anywhere}}
p{{margin:0 0 22px;opacity:.7;text-wrap:pretty}}
button{{font:inherit;font-weight:500;padding:7px 16px;border-radius:8px;border:0;background:CanvasText;color:Canvas;cursor:pointer;transition:transform .12s ease-out}}
button:active{{transform:scale(.97)}}button:focus-visible,a:focus-visible{{outline:2px solid Highlight;outline-offset:2px}}
a{{color:inherit;opacity:.7;margin-left:16px}}
small{{display:block;margin-top:26px;font:12px/1.4 ui-monospace,monospace;opacity:.45;overflow-wrap:anywhere}}
@media (prefers-reduced-motion:reduce){{button{{transition:none}}}}
</style></head><body><main><h1>{title}</h1><p>{body}</p><button{focus} onclick="location.reload()">Try Again</button>{plain}<small>{why} ({code})</small>{game}</main>
<script>addEventListener("online",()=>window.casinoOnline?casinoOnline():location.reload()){wait}</script></body></html>"#,
        why = esc(why),
        // It asks for the icon, not the page: the page's address may work only once (a sign-in's way back). In a Chromium
        // tab the page can't ask, and chromium_view.rs does.
        wait = if waits { r#";location.protocol[0]==="h"&&(function ask(){fetch("/favicon.ico",{mode:"no-cors",cache:"no-store"}).then(()=>location.reload(),()=>setTimeout(ask,document.hidden?4000:700))})()"# } else { "" },
    )
}

/// `localhost:3000`
fn local_address(address: &str) -> String {
    let Ok(u) = url::Url::parse(address) else { return host_of(address) };
    format!("{}{}", u.host_str().unwrap_or("localhost"), u.port().map(|p| format!(":{p}")).unwrap_or_default())
}

pub static QUICK_FULLSCREEN: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(true);

#[cfg(not(target_os = "macos"))]
static FULLSCREEN_CHANGED: std::sync::OnceLock<Box<dyn Fn(usize, bool) + Send + Sync>> = std::sync::OnceLock::new();

#[cfg(not(target_os = "macos"))]
fn fullscreen_changed() {
    if let Some(f) = FULLSCREEN_CHANGED.get() {
        f(0, false);
    }
}

#[cfg(target_os = "linux")]
thread_local!(static FULL_SCREEN_PAGES: std::cell::RefCell<Vec<webkit2gtk::WebView>> = const { std::cell::RefCell::new(Vec::new()) });

/// `f` runs when Valerie has to lay out again for a page's full screen: on the Mac when the page is back in Valerie's
/// window (or about to leave it: `f` gets its web view and which), elsewhere when a page starts or stops filling the window.
#[allow(unused_variables)]
pub fn on_page_fullscreen(wv: &WebView, f: impl Fn(usize, bool) + Send + Sync + 'static) {
    #[cfg(target_os = "macos")]
    mac::on_page_fullscreen(wv, Box::new(f));
    #[cfg(not(target_os = "macos"))]
    let _ = FULLSCREEN_CHANGED.set(Box::new(f));
}

/// Ends a page's full screen (the Mac only: elsewhere the page's own view fills the window).
#[allow(unused_variables)]
pub fn leave_page_fullscreen(wv: &WebView, stuck: bool) {
    #[cfg(target_os = "macos")]
    mac::leave_page_fullscreen(wv, stuck);
}

/// WebKit left this page behind in its full screen window (the Mac only).
#[allow(unused_variables)]
pub fn stranded_in_fullscreen(wv: &WebView) -> bool {
    #[cfg(target_os = "macos")]
    return mac::stranded_in_fullscreen(wv);
    #[cfg(not(target_os = "macos"))]
    false
}

/// Whether the mouse has left this window (false where Valerie can't tell).
#[allow(unused_variables)]
pub fn mouse_outside(window: &tao::window::Window) -> bool {
    #[cfg(target_os = "macos")]
    return mac::mouse_outside(window);
    #[cfg(not(target_os = "macos"))]
    false
}

/// A number for this web view, its own for as long as it's open.
pub fn webview_id(wv: &WebView) -> usize {
    #[cfg(target_os = "macos")]
    return mac::webview_id(wv);
    #[cfg(not(target_os = "macos"))]
    return wv as *const WebView as usize;
}

/// The engine's own word, not the page's: a page can't claim full screen without a real request.
#[allow(unused_variables)]
pub fn watch_page_fullscreen(wv: &WebView) {
    #[cfg(target_os = "macos")]
    mac::watch_page_fullscreen(wv);
    #[cfg(target_os = "windows")]
    {
        use webview2_com::ContainsFullScreenElementChangedEventHandler;
        use wry::WebViewExtWindows;
        let handler = ContainsFullScreenElementChangedEventHandler::create(Box::new(|_, _| {
            fullscreen_changed();
            Ok(())
        }));
        let mut token = 0i64;
        if let Err(e) = unsafe { wv.webview().add_ContainsFullScreenElementChanged(&handler, &mut token) } {
            crate::log::line("fullscreen", format!("can't watch full screen: {e}"));
        }
    }
    #[cfg(target_os = "linux")]
    {
        use webkit2gtk::WebViewExt;
        use wry::WebViewExtUnix;
        let view = wv.webview();
        // false: WebKitGTK goes on to make the window full screen itself, and the page only enters if it does.
        view.connect_enter_fullscreen(|v| {
            FULL_SCREEN_PAGES.with(|p| p.borrow_mut().push(v.clone()));
            fullscreen_changed();
            false
        });
        view.connect_leave_fullscreen(|v| {
            FULL_SCREEN_PAGES.with(|p| p.borrow_mut().retain(|x| x != v));
            fullscreen_changed();
            false
        });
    }
}

/// A page in full screen: on the Mac in WebKit's window, where Valerie mustn't move or hide it (whatever the setting);
/// elsewhere still in its view, which Valerie stretches over the window when quick full screen is on.
#[allow(unused_variables)]
pub fn in_page_fullscreen(wv: &WebView) -> bool {
    #[cfg(target_os = "macos")]
    return mac::in_page_fullscreen(wv);
    #[cfg(not(target_os = "macos"))]
    if !QUICK_FULLSCREEN.load(std::sync::atomic::Ordering::Relaxed) {
        return false;
    }
    #[cfg(target_os = "windows")]
    {
        use wry::WebViewExtWindows;
        let mut full = windows::core::BOOL(0);
        return unsafe { wv.webview().ContainsFullScreenElement(&mut full) }.is_ok() && full.as_bool();
    }
    #[cfg(target_os = "linux")]
    {
        use wry::WebViewExtUnix;
        let view = wv.webview();
        return FULL_SCREEN_PAGES.with(|p| p.borrow().contains(&view));
    }
}

/// `f` gets the webview whose floating video's return button was pressed (see `is_webview`).
#[allow(unused_variables)]
pub fn on_video_return(wv: &WebView, f: impl Fn(usize) + Send + Sync + 'static) {
    #[cfg(target_os = "macos")]
    mac::on_video_return(wv, Box::new(f));
}

#[allow(unused_variables)]
pub fn is_webview(wv: &WebView, id: usize) -> bool {
    #[cfg(target_os = "macos")]
    return mac::is_webview(wv, id);
    #[cfg(not(target_os = "macos"))]
    false
}

/// Get ready to send notifications; `on_click` receives a clicked notification's action.
pub fn notifications_init(on_click: impl Fn(String) + Send + Sync + 'static) {
    #[cfg(target_os = "macos")]
    mac::notifications_init(Box::new(on_click));
    #[cfg(not(target_os = "macos"))]
    let _ = on_click;
}

/// Show a system notification: macOS's own notification system when Valerie runs as an app, otherwise the best the
/// platform offers (a script on a bare macOS build, notify-send on Linux, a PowerShell script on Windows).
pub fn notify(n: &Note) {
    #[cfg(target_os = "macos")]
    if mac::notify_native(n) || mac::notify_legacy(n) {
        return;
    }
    let esc = |s: &str| s.replace('\\', "\\\\").replace('"', "\\\"");
    #[cfg(target_os = "macos")]
    let _ = crate::platform::command("osascript")
        .arg("-e")
        .arg(format!("display notification \"{}\" with title \"{}\" subtitle \"{}\"", esc(n.body), esc(n.title), esc(n.subtitle)))
        .spawn();
    #[cfg(all(unix, not(target_os = "macos")))]
    let _ = crate::platform::command("notify-send").args([n.title, &format!("{}\n{}", n.subtitle, n.body)]).spawn();
    // Through the system's notification service; the words go in as text, so a site's can't become script or markup.
    #[cfg(windows)]
    {
        let _ = esc;
        const SCRIPT: &str = r#"$k='HKCU:\Software\Classes\AppUserModelId\dev.valerie.browser'
if(!(Test-Path $k)){New-Item $k -Force|Out-Null;Set-ItemProperty $k DisplayName Valerie}
[void][Windows.UI.Notifications.ToastNotificationManager,Windows.UI.Notifications,ContentType=WindowsRuntime]
[void][Windows.Data.Xml.Dom.XmlDocument,Windows.Data.Xml.Dom,ContentType=WindowsRuntime]
$x=[Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent(1)
$t=$x.GetElementsByTagName('text')
[void]$t.Item(0).AppendChild($x.CreateTextNode($env:VALERIE_NOTE_TITLE))
[void]$t.Item(1).AppendChild($x.CreateTextNode($env:VALERIE_NOTE_BODY))
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('dev.valerie.browser').Show([Windows.UI.Notifications.ToastNotification]::new($x))"#;
        let body = if n.subtitle.is_empty() { n.body.to_string() } else { format!("{}\n{}", n.subtitle, n.body) };
        let shown = crate::platform::command("powershell")
            .args(["-NoProfile", "-NonInteractive", "-Command", SCRIPT])
            .env("VALERIE_NOTE_TITLE", n.title)
            .env("VALERIE_NOTE_BODY", body)
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn();
        if let Err(e) = shown {
            crate::log::line("notify", format!("couldn't show a notification: {e}"));
        }
    }
}

/// Today's local date, weekday and time: ("2026-10-16", "Thu", "Thursday 16 October", "08:02").
pub fn local_day() -> (String, String, String, String) {
    match local_time(crate::state::now()) {
        Some(t) => (
            t.date(),
            WEEKDAYS[t.weekday][..3].to_string(),
            format!("{} {} {}", WEEKDAYS[t.weekday], t.day, MONTHS[t.month as usize - 1]),
            format!("{:02}:{:02}", t.hour, t.min),
        ),
        None => (format!("day {}", crate::state::now() / 86400), String::new(), String::new(), String::new()),
    }
}

/// A question with several answers on a webview's window; `done(Some(i))` for the i-th button. Elsewhere `None`.
pub fn choose(wv: &WebView, title: &str, body: &str, buttons: &[&str], done: impl FnOnce(Option<usize>) + 'static) {
    #[cfg(target_os = "macos")]
    mac::choose(wv, title, body, buttons, move |i| done(Some(i)));
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (wv, title, body, buttons);
        done(None);
    }
}

/// `choose`, for a question that `close_question` can take away again when it's answered somewhere else.
pub fn choose_as(name: &str, wv: &WebView, title: &str, body: &str, buttons: &[&str], done: impl FnOnce(Option<usize>) + 'static) {
    #[cfg(target_os = "macos")]
    mac::choose_as(name, wv, title, body, buttons, move |i| done(Some(i)));
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (name, wv, title, body, buttons);
        done(None);
    }
}

pub fn close_question(name: &str) {
    #[cfg(target_os = "macos")]
    mac::close_question(name);
    #[cfg(not(target_os = "macos"))]
    let _ = name;
}

/// Pick a folder in the system's folder window. None when cancelled, and elsewhere than macOS (ask for a path instead).
pub fn pick_folder(message: &str) -> Option<std::path::PathBuf> {
    #[cfg(target_os = "macos")]
    return mac::pick_folder(message);
    #[cfg(not(target_os = "macos"))]
    {
        let _ = message;
        None
    }
}

/// The system's share menu for a page (macOS only; `share_page` is hidden elsewhere).
pub fn share(wv: &WebView, url: &str) {
    #[cfg(target_os = "macos")]
    mac::share(wv, url);
    #[cfg(not(target_os = "macos"))]
    let _ = (wv, url);
}

/// Pick files to open in the system's file window; empty when cancelled.
pub fn pick_files(message: &str) -> Vec<std::path::PathBuf> {
    #[cfg(target_os = "macos")]
    return mac::pick_files(message);
    #[cfg(target_os = "windows")]
    return windows_pick_files(message);
    #[cfg(target_os = "linux")]
    {
        use gtk::prelude::*;
        let d = gtk::FileChooserDialog::with_buttons(
            Some(message),
            None::<&gtk::Window>,
            gtk::FileChooserAction::Open,
            &[("_Cancel", gtk::ResponseType::Cancel), ("_Open", gtk::ResponseType::Accept)],
        );
        d.set_select_multiple(true);
        let files = if d.run() == gtk::ResponseType::Accept { d.filenames() } else { Vec::new() };
        d.close();
        files
    }
}

/// The Windows file window (IFileOpenDialog), several files allowed.
#[cfg(target_os = "windows")]
fn windows_pick_files(message: &str) -> Vec<std::path::PathBuf> {
    use windows::core::HSTRING;
    use windows::Win32::System::Com::{CoCreateInstance, CoInitializeEx, CoTaskMemFree, CLSCTX_INPROC_SERVER, COINIT_APARTMENTTHREADED};
    use windows::Win32::UI::Shell::{FileOpenDialog, IFileOpenDialog, FOS_ALLOWMULTISELECT, FOS_FILEMUSTEXIST, SIGDN_FILESYSPATH};
    unsafe {
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
        let Ok(d) = CoCreateInstance::<_, IFileOpenDialog>(&FileOpenDialog, None, CLSCTX_INPROC_SERVER) else { return Vec::new() };
        if let Ok(o) = d.GetOptions() {
            let _ = d.SetOptions(o | FOS_ALLOWMULTISELECT | FOS_FILEMUSTEXIST);
        }
        let _ = d.SetTitle(&HSTRING::from(message));
        if d.Show(None).is_err() {
            return Vec::new();
        }
        let Ok(items) = d.GetResults() else { return Vec::new() };
        let n = items.GetCount().unwrap_or(0);
        (0..n)
            .filter_map(|i| {
                let p = items.GetItemAt(i).ok()?.GetDisplayName(SIGDN_FILESYSPATH).ok()?;
                let path = p.to_string().ok();
                CoTaskMemFree(Some(p.0 as _));
                path.map(std::path::PathBuf::from)
            })
            .collect()
    }
}

/// Where the computer is, for a site's navigator.geolocation; other systems' web views have their own, so only the Mac uses this.
pub fn locate(done: impl FnOnce(serde_json::Value) + 'static) {
    #[cfg(target_os = "macos")]
    mac::locate(Box::new(done));
    #[cfg(not(target_os = "macos"))]
    done(serde_json::json!({ "error": 2, "message": "Location isn't available" }));
}

/// Ask a yes/no question on a webview's window (a sheet); `done(true)` for yes. Elsewhere it answers no.
pub fn ask(wv: &WebView, title: &str, body: &str, yes: &str, no: &str, done: impl FnOnce(bool) + 'static) {
    #[cfg(target_os = "macos")]
    mac::ask(wv, title, body, yes, no, done);
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (wv, title, body, yes, no);
        done(false);
    }
}

/// A moment (seconds) as local "Thu 09:00" (or "09:00" if it's today).
pub fn local_time_of(secs: u64) -> String {
    let (Some(t), Some(today)) = (local_time(secs), local_time(crate::state::now())) else { return format!("{secs}") };
    if t.date() == today.date() {
        format!("{:02}:{:02}", t.hour, t.min)
    } else {
        format!("{} {:02}:{:02}", &WEEKDAYS[t.weekday][..3], t.hour, t.min)
    }
}

const WEEKDAYS: [&str; 7] = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
const MONTHS: [&str; 12] = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];

/// A moment on the computer's clock, in its time zone.
struct LocalTime {
    year: i32,
    month: u32,
    day: u32,
    weekday: usize,
    hour: u32,
    min: u32,
    sec: u32,
}

impl LocalTime {
    fn date(&self) -> String {
        format!("{:04}-{:02}-{:02}", self.year, self.month, self.day)
    }
}

/// Read straight from the C library (this runs every tick; starting `date` each time was a process per call).
fn local_time(secs: u64) -> Option<LocalTime> {
    #[cfg(unix)]
    {
        use std::ffi::{c_char, c_int, c_long};
        #[repr(C)]
        struct Tm {
            sec: c_int,
            min: c_int,
            hour: c_int,
            mday: c_int,
            mon: c_int,
            year: c_int,
            wday: c_int,
            yday: c_int,
            isdst: c_int,
            gmtoff: c_long,
            zone: *const c_char,
        }
        extern "C" {
            fn tzset();
            fn localtime_r(t: *const i64, out: *mut Tm) -> *mut Tm;
        }
        let t = secs as i64;
        let mut tm: Tm = unsafe { std::mem::zeroed() };
        // tzset picks up a time zone change (localtime_r alone needn't).
        if unsafe { tzset(); localtime_r(&t, &mut tm) }.is_null() {
            return None;
        }
        Some(LocalTime {
            year: tm.year + 1900,
            month: (tm.mon + 1) as u32,
            day: tm.mday as u32,
            weekday: tm.wday.clamp(0, 6) as usize,
            hour: tm.hour as u32,
            min: tm.min as u32,
            sec: tm.sec as u32,
        })
    }
    #[cfg(not(unix))]
    {
        let _ = secs;
        None
    }
}

/// A saved cookie (from WebKit's Cookies.binarycookies).
#[derive(Debug, Clone, Default, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(default)]
pub struct Cookie {
    pub domain: String,
    pub name: String,
    pub path: String,
    pub value: String,
    /// Seconds since 1970; 0 for one that lasts until the browser quits.
    pub expires: f64,
    pub secure: bool,
    pub http_only: bool,
    /// strict | lax | none; empty when the site didn't say.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub same_site: String,
}

#[cfg(target_os = "macos")]
impl Cookie {
    /// As Chromium's `Network.setCookie` takes it. One for a single host has no domain: with one, its subdomains get it too.
    pub fn for_chromium(&self) -> serde_json::Value {
        let host = self.domain.trim_start_matches('.');
        let mut c = serde_json::json!({
            "name": self.name, "value": self.value, "path": self.path, "secure": self.secure, "httpOnly": self.http_only,
            "url": format!("{}://{host}/", if self.secure { "https" } else { "http" }),
        });
        if self.domain.starts_with('.') {
            c["domain"] = self.domain.clone().into();
        }
        if self.expires > 0.0 {
            c["expires"] = self.expires.into();
        }
        match self.same_site.as_str() {
            "strict" => c["sameSite"] = "Strict".into(),
            "lax" => c["sameSite"] = "Lax".into(),
            "none" if self.secure => c["sameSite"] = "None".into(),
            _ => {}
        }
        c
    }
}

/// Read WebKit's Cookies.binarycookies: "cook", page count and sizes (big-endian), then pages of cookie records
/// (little-endian) with null-terminated strings and dates counted from 2001.
pub fn read_binary_cookies(data: &[u8]) -> Vec<Cookie> {
    binary_cookies(data).into_iter().map(|c| c.0).collect()
}

/// The same with each cookie's flags, and whether it only counts inside another site (a partitioned one).
pub fn binary_cookies(data: &[u8]) -> Vec<(Cookie, usize, bool)> {
    let be = |b: &[u8], i: usize| b.get(i..i + 4).map(|s| u32::from_be_bytes(s.try_into().unwrap()) as usize);
    let le = |b: &[u8], i: usize| b.get(i..i + 4).map(|s| u32::from_le_bytes(s.try_into().unwrap()) as usize);
    let f64le = |b: &[u8], i: usize| b.get(i..i + 8).map(|s| f64::from_le_bytes(s.try_into().unwrap()));
    let text = |b: &[u8], i: usize| b.get(i..).map(|s| String::from_utf8_lossy(&s[..s.iter().position(|&c| c == 0).unwrap_or(s.len())]).into_owned());
    let mut out = Vec::new();
    if data.get(..4) != Some(b"cook") {
        return out;
    }
    let Some(pages) = be(data, 4) else { return out };
    let sizes: Vec<usize> = (0..pages).map_while(|i| be(data, 8 + i * 4)).collect();
    let mut at = 8 + pages * 4;
    for size in sizes {
        let Some(page) = data.get(at..at + size) else { break };
        at += size;
        let n = le(page, 4).unwrap_or(0);
        for k in 0..n {
            let Some(off) = le(page, 8 + k * 4) else { break };
            let Some(c) = page.get(off..) else { continue };
            let (Some(flags), Some(u), Some(nm), Some(p), Some(v), Some(exp)) = (le(c, 8), le(c, 16), le(c, 20), le(c, 24), le(c, 28), f64le(c, 40)) else { continue };
            let (Some(domain), Some(name), Some(path), Some(value)) = (text(c, u), text(c, nm), text(c, p), text(c, v)) else { continue };
            // A property list may follow the strings; the flags say how long it is.
            let more = le(c, 0).and_then(|size| c.get(size.checked_sub(flags >> 8)?..size)).filter(|m| !m.is_empty());
            let apart = more.is_some_and(|m| plist::Value::from_reader(std::io::Cursor::new(m)).ok().and_then(plist::Value::into_dictionary).is_none_or(|d| d.contains_key("StoragePartition")));
            let cookie = Cookie { domain, name, path, value, expires: exp + 978_307_200.0, secure: flags & 1 != 0, http_only: flags & 4 != 0, ..Default::default() };
            out.push((cookie, flags, apart));
        }
    }
    out
}

/// Whether passkeys can work in Valerie's pages. On Mac WebKit only does them for a browser Apple has granted
/// `com.apple.developer.web-browser.public-key-credential`; Windows hands them to Windows Hello.
pub fn passkeys_work() -> bool {
    #[cfg(target_os = "macos")]
    {
        static WORKS: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
        *WORKS.get_or_init(|| mac::has_entitlement("com.apple.developer.web-browser.public-key-credential"))
    }
    #[cfg(not(target_os = "macos"))]
    true
}

/// Safari's saved cookies (it keeps them in its sandbox, which needs Full Disk Access to read).
/// Every Safari profile's, newest file first so its copy of a cookie wins, with when Safari last saved one and how
/// many files there were. `VALERIE_SAFARI_COOKIES` points at another Safari data folder, for tests.
pub fn safari_cookies() -> Result<(Vec<Cookie>, Option<std::time::SystemTime>, usize), std::io::ErrorKind> {
    let lib = match std::env::var_os("VALERIE_SAFARI_COOKIES") {
        Some(p) => std::path::PathBuf::from(p),
        None => dirs::home_dir().ok_or(std::io::ErrorKind::NotFound)?.join("Library/Containers/com.apple.Safari/Data/Library"),
    };
    let default = lib.join("Cookies/Cookies.binarycookies");
    std::fs::metadata(&default).map_err(|e| e.kind())?;
    // Other Safari profiles keep theirs under WebKit/WebsiteDataStore/<profile id>/.
    let mut files = vec![default];
    let mut dirs = vec![(lib.join("WebKit/WebsiteDataStore"), 0)];
    while let Some((dir, depth)) = dirs.pop() {
        for e in std::fs::read_dir(&dir).into_iter().flatten().flatten() {
            let p = e.path();
            if p.is_dir() && depth < 3 {
                dirs.push((p, depth + 1));
            } else if p.extension().is_some_and(|x| x == "binarycookies") {
                files.push(p);
            }
        }
    }
    let mut read: Vec<(std::time::SystemTime, Vec<Cookie>)> = files
        .iter()
        .filter_map(|f| Some((std::fs::metadata(f).and_then(|m| m.modified()).ok()?, std::fs::read(f).ok().map(|d| read_binary_cookies(&d))?)))
        .collect();
    read.sort_by(|a, b| b.0.cmp(&a.0));
    let saved = read.first().map(|r| r.0);
    let mut seen = std::collections::HashSet::new();
    let cookies = read.into_iter().flat_map(|r| r.1).filter(|c| seen.insert((c.domain.clone(), c.name.clone(), c.path.clone()))).collect();
    Ok((cookies, saved, files.len()))
}

/// Put cookies into a web view's profile; `done` gets how many were set.
pub fn set_cookies(wv: &WebView, cookies: Vec<Cookie>, done: impl FnOnce(usize) + 'static) {
    #[cfg(target_os = "macos")]
    if crate::chromium_view::shows(wv) {
        return crate::chromium_view::set_cookies(wv, cookies.iter().map(Cookie::for_chromium).collect(), done);
    }
    #[cfg(target_os = "macos")]
    mac::set_cookies(wv, cookies, done);
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (wv, cookies);
        done(0);
    }
}

/// The site that a cookie's domain belongs to: "accounts.example.com" → "example.com".
fn cookie_site(domain: &str) -> String {
    let host = domain.trim_start_matches('.').to_ascii_lowercase();
    crate::filters::base_domain(&host).to_string()
}

/// Every cookie that WebKit keeps for a profile, the way Chromium takes them.
#[cfg(target_os = "macos")]
pub use mac::cookies_for_chromium;

/// The sites that have cookies in a profile, whether or not a tab of it is open.
pub fn sites_with_cookies(profile: &str, done: impl FnOnce(std::collections::BTreeSet<String>) + 'static) {
    #[cfg(target_os = "macos")]
    mac::cookie_domains(profile, move |all| done(all.iter().map(|d| cookie_site(d)).collect()));
    #[cfg(not(target_os = "macos"))]
    {
        let _ = profile;
        done(Default::default());
    }
}

/// Which of another browser's cookies a profile can take: sites that have cookies there already keep theirs. `done` gets
/// those cookies, their sites, and the sites left as they are.
pub fn cookies_to_bring(profile: &str, cookies: Vec<Cookie>, done: impl FnOnce(Vec<Cookie>, std::collections::BTreeSet<String>, std::collections::BTreeSet<String>) + 'static) {
    sites_with_cookies(profile, move |have| {
        let (stay, new): (Vec<Cookie>, Vec<Cookie>) = cookies.into_iter().partition(|c| have.contains(&cookie_site(&c.domain)));
        let sites = |l: &[Cookie]| l.iter().map(|c| cookie_site(&c.domain)).collect();
        let (kept, brought) = (sites(&stay), sites(&new));
        done(new, brought, kept);
    });
}

/// Signs a profile in with these cookies.
pub fn bring_cookies(profile: &str, cookies: Vec<Cookie>, done: impl FnOnce() + 'static) {
    #[cfg(target_os = "macos")]
    mac::add_cookies(profile, cookies, done);
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (profile, cookies);
        done();
    }
}

/// Signs a profile out of these sites. `done` hears whether all of their cookies are gone.
pub fn forget_sites(profile: &str, sites: std::collections::BTreeSet<String>, done: impl FnOnce(bool) + 'static) {
    #[cfg(target_os = "macos")]
    mac::forget_cookies(
        profile,
        move |d| sites.contains(&cookie_site(d)),
        |left| {
            if left > 0 {
                crate::log::line("import", format!("{left} imported cookies are still there after they were deleted"));
            }
            done(left == 0);
        },
    );
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (profile, sites);
        done(true);
    }
}

/// Bring logins from runs of the bare `valerie` binary (WebKit keeps those apart, under ~/Library/WebKit/valerie)
/// into the app's own (~/Library/WebKit/dev.valerie.browser), once. A profile only the bare binary had is copied
/// whole; one both had gets the other's cookies where they're newer. Call before any page view exists.
pub fn merge_bare_logins(marker: &std::path::Path, profiles: &[String]) {
    #[cfg(target_os = "macos")]
    mac::merge_bare_logins(marker, profiles);
    #[cfg(not(target_os = "macos"))]
    let _ = (marker, profiles);
}

#[cfg(test)]
mod cookie_tests {
    /// One page holding one cookie, laid out like WebKit writes it.
    fn blob(domain: &str, name: &str, path: &str, value: &str, expires_2001: f64, flags: u32) -> Vec<u8> {
        let mut c = vec![0u8; 56];
        let mut strings = Vec::new();
        let mut offs = [0u32; 4];
        for (i, s) in [domain, name, path, value].iter().enumerate() {
            offs[i] = (56 + strings.len()) as u32;
            strings.extend_from_slice(s.as_bytes());
            strings.push(0);
        }
        c[8..12].copy_from_slice(&flags.to_le_bytes());
        for (i, o) in offs.iter().enumerate() {
            c[16 + i * 4..20 + i * 4].copy_from_slice(&o.to_le_bytes());
        }
        c[40..48].copy_from_slice(&expires_2001.to_le_bytes());
        c.extend(strings);
        let size = c.len() as u32;
        c[0..4].copy_from_slice(&size.to_le_bytes());
        let mut page = vec![0, 0, 1, 0];
        page.extend(1u32.to_le_bytes());
        page.extend(16u32.to_le_bytes()); // the cookie starts after header, count, one offset, footer
        page.extend([0u8; 4]);
        page.extend(c);
        let mut out = b"cook".to_vec();
        out.extend(1u32.to_be_bytes());
        out.extend((page.len() as u32).to_be_bytes());
        out.extend(page);
        out
    }

    #[test]
    fn reads_every_safari_profile_newest_first() {
        let lib = std::env::temp_dir().join(format!("valerie-safari-{}", std::process::id()));
        let prof = lib.join("WebKit/WebsiteDataStore/ABC-123/Cookies");
        std::fs::create_dir_all(lib.join("Cookies")).unwrap();
        std::fs::create_dir_all(&prof).unwrap();
        std::fs::write(lib.join("Cookies/Cookies.binarycookies"), blob(".gemini.com", "sid", "/", "old", 9e8, 0)).unwrap();
        std::thread::sleep(std::time::Duration::from_millis(20));
        std::fs::write(prof.join("Cookies.binarycookies"), blob(".gemini.com", "sid", "/", "new", 9e8, 0)).unwrap();
        std::env::set_var("VALERIE_SAFARI_COOKIES", &lib);
        let (c, saved, files) = super::safari_cookies().unwrap();
        std::env::remove_var("VALERIE_SAFARI_COOKIES");
        let _ = std::fs::remove_dir_all(&lib);
        assert_eq!((files, c.len(), c[0].value.as_str()), (2, 1, "new"));
        assert!(saved.is_some());
    }

    #[cfg(unix)]
    #[test]
    fn local_time_matches_date() {
        let out = std::process::Command::new("date").arg("+%Y-%m-%d|%a|%A %-d %B|%H:%M").output().unwrap();
        let want = String::from_utf8_lossy(&out.stdout).trim().to_string();
        let (a, b, c, d) = super::local_day();
        assert_eq!(format!("{a}|{b}|{c}|{d}"), want);
        assert_eq!(super::local_time_of(crate::state::now()), d);
        assert!(super::local_time_of(crate::state::now() - 3 * 86400).starts_with(&super::WEEKDAYS[(super::local_time(crate::state::now() - 3 * 86400).unwrap().weekday)][..3]));
    }

    #[test]
    fn picks_terminal_editors() {
        assert_eq!(super::terminal_command("vim"), Some("vim"));
        assert_eq!(super::terminal_command("nvim -O"), Some("nvim -O"));
        assert_eq!(super::terminal_command("terminal: less -N"), Some("less -N"));
        assert_eq!(super::terminal_command("Visual Studio Code"), None);
        assert_eq!(super::terminal_command("default"), None);
        assert_eq!(super::shell_quote("/a b/it's.yaml"), "'/a b/it'\\''s.yaml'");
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn reads_own_entitlements() {
        assert!(!super::passkeys_work());
        if let Ok(e) = std::env::var("VALERIE_EXPECT_ENTITLEMENT") {
            assert!(super::mac::has_entitlement(&e), "{e}");
        }
    }

    #[test]
    fn reads_webkit_cookies() {
        let got = super::read_binary_cookies(&blob(".example.com", "sid", "/", "abc", 1_000_000.0, 5));
        assert_eq!(got.len(), 1);
        let c = &got[0];
        assert_eq!((c.domain.as_str(), c.name.as_str(), c.path.as_str(), c.value.as_str()), (".example.com", "sid", "/", "abc"));
        assert_eq!(c.expires, 979_307_200.0);
        assert!(c.secure && c.http_only);
        assert!(super::read_binary_cookies(b"nope").is_empty());
    }

    /// `VALERIE_COOKIES=<path to Cookies.binarycookies> cargo test real_cookie_file -- --ignored --nocapture`
    #[test]
    #[ignore]
    fn real_cookie_file() {
        let path = std::env::var("VALERIE_COOKIES").expect("set VALERIE_COOKIES");
        let got = super::read_binary_cookies(&std::fs::read(path).unwrap());
        let mut sites: Vec<&str> = got.iter().map(|c| c.domain.trim_start_matches('.')).collect();
        sites.sort();
        sites.dedup();
        println!("{} cookies from {} sites, e.g. {:?}", got.len(), sites.len(), &sites[..sites.len().min(8)]);
        assert!(!got.is_empty());
    }
}

#[cfg(test)]
mod error_page_tests {
    use super::{error_page_html, host_of};

    #[test]
    fn host_never_includes_path_or_login() {
        assert_eq!(host_of("https://user:pw@www.example.com:8443/a?token=1"), "example.com");
        assert_eq!(host_of("http://localhost:3000"), "localhost");
    }

    #[test]
    fn error_page_escapes_and_offers_http_only_when_refused() {
        let refused = error_page_html("https://exa<b>mple.com/x?a=\"1\"", -1004, "Could not <connect>", true);
        assert!(refused.contains("exa&lt;b&gt;mple.com refused to connect") && !refused.contains("<b>mple"));
        assert!(refused.contains(r#"href="http://exa&lt;b&gt;mple.com/x?a=&quot;1&quot;""#) && refused.contains("Could not &lt;connect&gt; (-1004)"));
        assert!(!refused.contains("favicon.ico"));
        let local = error_page_html("http://localhost:3000/back?code=1", -1004, "refused", true);
        assert!(local.contains("Nothing is running on localhost:3000<") && local.contains("favicon.ico"));
        assert!(!error_page_html("http://localhost:3000/", -1005, "dropped", true).contains("favicon.ico"));
        let cert = error_page_html("https://example.com/", -1202, "untrusted", true);
        assert!(cert.contains("isn't private") && !cert.contains("Try without https"));
        assert!(error_page_html("https://example.com/", -1009, "offline", true).contains("You're offline"));
        assert!(error_page_html("http://localhost:6000/", super::PORT_KEPT_SHUT, "blocked", true).contains("Browsers don't open this port"));
    }

    #[test]
    fn blackjack_only_when_offline_and_switched_on() {
        assert!(error_page_html("https://example.com/", -1009, "offline", true).contains("id=\"casino\""));
        assert!(!error_page_html("https://example.com/", -1009, "offline", false).contains("id=\"casino\""));
        assert!(!error_page_html("https://example.com/", -1004, "refused", true).contains("id=\"casino\""));
    }
}

#[cfg(all(test, target_os = "macos"))]
mod command_tests {
    #[test]
    fn half_a_character_from_a_page_is_no_crash() {
        use objc2_foundation::NSString;
        let made = |units: &[u16]| -> objc2::rc::Retained<NSString> {
            unsafe { objc2::msg_send![objc2::class!(NSString), stringWithCharacters: units.as_ptr(), length: units.len()] }
        };
        assert_eq!(wry::text(&made(&[0x61, 0xd800, 0x62])), "a\u{fffd}b");
        assert_eq!(wry::text(&made(&[0xd83d, 0xde00])), "\u{1f600}");
        assert_eq!(wry::text(&NSString::from_str("Zoë")), "Zoë");
    }

    #[test]
    fn programs_start_by_their_full_path() {
        let full = |p: &str| super::full_path(p.as_ref(), "relative:/nowhere:/bin:/usr/bin").to_string_lossy().into_owned();
        assert_eq!([full("sh"), full("env"), full("/opt/x"), full("./x"), full("no-such-program")], ["/bin/sh", "/usr/bin/env", "/opt/x", "./x", "/usr/bin/no-such-program"]);
        assert_eq!(super::command("no-such-program").env("PATH", "/bin").output().unwrap_err().kind(), std::io::ErrorKind::NotFound);
        assert_eq!(super::command("echo").arg("hi").env("PATH", "/nowhere").output().unwrap().stdout, b"hi\n");
    }
}
