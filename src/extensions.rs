//! Browser extensions: unpacked web extensions (a folder with a manifest.json) in `<config dir>/extensions/`, run by
//! WebKit's own extension support on macOS 15.4 and later. Each is loaded once the user has allowed it.
use serde_json::Value;
use std::path::{Path, PathBuf};

/// An extension folder and what its manifest says.
#[derive(Debug, Clone)]
pub struct Found {
    /// The folder's name (how settings and the command bar refer to it).
    pub name: String,
    pub dir: PathBuf,
    pub title: String,
    pub description: String,
    pub version: String,
    /// Sites and permissions it asks for, for the "Load this extension?" question.
    pub wants: Vec<String>,
    /// A fingerprint of its manifest: a changed manifest is asked about again.
    pub print: String,
    /// It has a toolbar button (which may open a popup), and an options page.
    pub button: bool,
    pub options: bool,
    /// A `.appex` bundle from an installed Mac app (or a symlink to one), not an unpacked folder.
    pub appex: bool,
    /// What it uses that Valerie can't do (see `limits`).
    pub limits: Vec<String>,
    /// It has a page of its own for new tabs.
    pub new_tab: bool,
}

/// Permissions WebKit's extension engine provides; an extension asking for any other (most are Chrome-only) won't get it.
const ENGINE_PERMISSIONS: &[&str] = &[
    "activeTab", "alarms", "clipboardWrite", "contextMenus", "cookies", "declarativeNetRequest", "declarativeNetRequestFeedback",
    "declarativeNetRequestWithHostAccess", "menus", "nativeMessaging", "scripting", "storage", "tabs", "unlimitedStorage",
    "webNavigation", "webRequest",
];

/// Chrome permissions Valerie fills in for Chrome Web Store extensions (ui/extension-shim.js, src/ext_more.rs).
const SHIM_PERMISSIONS: &[&str] = &["clipboardRead", "idle", "notifications", "offscreen", "sidePanel", "webRequestAuthProvider"];

/// What an extension's manifest asks for that won't work in Valerie: permissions the engine lacks, and parts Valerie
/// doesn't show yet. Empty when everything it declares is covered. `shimmed`: it gets Valerie's Chrome fill-ins.
pub fn limits(m: &Value, shimmed: bool) -> Vec<String> {
    let chrome_only: Vec<&str> = m["permissions"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .filter(|p| !p.contains("://") && *p != "<all_urls>" && !ENGINE_PERMISSIONS.contains(p))
        .filter(|p| !(shimmed && SHIM_PERMISSIONS.contains(p)))
        .collect();
    let mut out = Vec::new();
    if !chrome_only.is_empty() {
        out.push(format!("Chrome-only features ({})", chrome_only.join(", ")));
    }
    let perms = |name: &str| m["permissions"].as_array().is_some_and(|a| a.iter().any(|p| p == name));
    if (m.get("side_panel").is_some() && !(shimmed && perms("sidePanel"))) || m.get("sidebar_action").is_some() {
        out.push("a side panel".into());
    }
    if m.get("devtools_page").is_some() {
        out.push("developer tools panels".into());
    }
    if m["chrome_url_overrides"].as_object().is_some_and(|o| o.keys().any(|k| k != "newtab")) {
        out.push("replacing the history or bookmarks page".into());
    }
    out
}

/// `new_tab_url: extension` or `extension:<folder>`: which extension's page new tabs show ("" = the first that has one).
pub fn for_new_tabs(setting: &str) -> Option<&str> {
    match setting.trim().strip_prefix("extension")? {
        "" => Some(""),
        rest => rest.strip_prefix(':').filter(|r| !r.starts_with("//")).map(str::trim),
    }
}

/// A manifest field that may be a `__MSG_key__` placeholder, looked up in the extension's default-language messages.
pub fn manifest_text(m: &Value, field: &str, dir: &Path) -> String {
    let raw = m[field].as_str().unwrap_or("");
    let Some(key) = raw.strip_prefix("__MSG_").and_then(|k| k.strip_suffix("__")).map(str::to_ascii_lowercase) else { return raw.to_string() };
    let file = dir.join("_locales").join(m["default_locale"].as_str().unwrap_or("en")).join("messages.json");
    let messages: Value = std::fs::read_to_string(file).ok().and_then(|t| serde_json::from_str(t.trim_start_matches('\u{feff}')).ok()).unwrap_or_default();
    let found = messages.as_object().and_then(|o| o.iter().find(|(k, _)| k.to_ascii_lowercase() == key)).and_then(|(_, v)| v["message"].as_str());
    found.unwrap_or("").to_string()
}

/// Why extensions can't run here, when they can't (shown in place of their status).
pub fn unsupported_reason() -> &'static str {
    if cfg!(target_os = "macos") { "needs macOS 15.4 or later" } else { "browser extensions only run on Mac so far" }
}

/// A Safari extension inside an installed app.
#[derive(Debug, Clone)]
pub struct InApp {
    /// The app's name, e.g. "Bitwarden".
    pub app: String,
    pub appex: PathBuf,
}

/// Safari extensions inside the apps in /Applications and ~/Applications (Mac only).
pub fn in_apps() -> Vec<InApp> {
    if !cfg!(target_os = "macos") {
        return vec![];
    }
    apps_in(&[PathBuf::from("/Applications"), dirs::home_dir().unwrap_or_default().join("Applications")])
}

fn apps_in(roots: &[PathBuf]) -> Vec<InApp> {
    let mut out = Vec::new();
    for app in roots.iter().flat_map(|r| std::fs::read_dir(r).into_iter().flatten().flatten()) {
        let app = app.path();
        if app.extension().is_none_or(|x| x != "app") {
            continue;
        }
        for ex in std::fs::read_dir(app.join("Contents/PlugIns")).into_iter().flatten().flatten() {
            let ex = ex.path();
            let point = plist::Value::from_file(ex.join("Contents/Info.plist")).ok().and_then(|v| {
                v.as_dictionary()?.get("NSExtension")?.as_dictionary()?.get("NSExtensionPointIdentifier")?.as_string().map(str::to_string)
            });
            if point.as_deref() == Some("com.apple.Safari.web-extension") && ex.join("Contents/Resources/manifest.json").is_file() {
                let name = app.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
                out.push(InApp { app: name, appex: ex });
            }
        }
    }
    out.sort_by(|a, b| a.app.to_lowercase().cmp(&b.app.to_lowercase()));
    out
}

/// Put a link to an app's Safari extension in the extensions folder (`dir/<app name>`); returns the folder name.
pub fn add_from_app(e: &InApp, dir: &Path) -> anyhow::Result<String> {
    use anyhow::Context;
    let name = e.app.to_lowercase().split(|c: char| !c.is_ascii_alphanumeric()).filter(|w| !w.is_empty()).collect::<Vec<_>>().join("-");
    anyhow::ensure!(!name.is_empty(), "{} has no usable name", e.app);
    std::fs::create_dir_all(dir).with_context(|| format!("couldn't make {}", dir.display()))?;
    let link = dir.join(&name);
    if let Ok(to) = std::fs::read_link(&link) {
        if to == e.appex {
            return Ok(name);
        }
    }
    anyhow::ensure!(!link.exists() && link.symlink_metadata().is_err(), "there's already an extension called {name} in {}", dir.display());
    #[cfg(unix)]
    std::os::unix::fs::symlink(&e.appex, &link).with_context(|| format!("couldn't link {} into {}", e.appex.display(), dir.display()))?;
    #[cfg(not(unix))]
    anyhow::bail!("Safari extensions only run on Mac");
    Ok(name)
}

pub fn dir(config: &crate::config::ExtensionsConfig) -> PathBuf {
    let f = config.folder.trim();
    if f.is_empty() {
        return crate::config::config_dir().join("extensions");
    }
    match f.strip_prefix("~/") {
        Some(rest) => dirs::home_dir().unwrap_or_default().join(rest),
        None => PathBuf::from(f),
    }
}

/// Turn one extension on or off in the settings (`extensions.turned_off`); a running Valerie follows the file.
pub fn set_on(config: &crate::config::ExtensionsConfig, name: &str, on: bool) -> anyhow::Result<()> {
    let mut off: Vec<&str> = config.turned_off.iter().map(String::as_str).filter(|n| *n != name).collect();
    if !on {
        off.push(name);
    }
    crate::config::set_setting(&["extensions", "turned_off"], &serde_json::to_string(&off)?)
}

/// Extension folders (each with a manifest.json), sorted by name.
pub fn find(root: &Path) -> Vec<Found> {
    let mut out: Vec<Found> = std::fs::read_dir(root)
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| {
            let dir = e.path();
            let appex = std::fs::canonicalize(&dir).ok().is_some_and(|p| p.extension().is_some_and(|x| x == "appex"));
            let manifest = if appex { dir.join("Contents/Resources/manifest.json") } else { dir.join("manifest.json") };
            let text = std::fs::read_to_string(manifest).ok()?;
            let m: Value = serde_json::from_str(text.trim_start_matches('\u{feff}')).ok()?;
            let name = e.file_name().to_string_lossy().into_owned();
            let base = if appex { dir.join("Contents/Resources") } else { dir.clone() };
            let title = Some(manifest_text(&m, "name", &base)).filter(|t| !t.is_empty()).unwrap_or_else(|| name.clone());
            let mut wants: Vec<String> = ["permissions", "host_permissions"]
                .iter()
                .flat_map(|k| m[*k].as_array().cloned().unwrap_or_default())
                .filter_map(|v| v.as_str().map(str::to_string))
                .collect();
            for cs in m["content_scripts"].as_array().into_iter().flatten() {
                wants.extend(cs["matches"].as_array().into_iter().flatten().filter_map(|v| v.as_str().map(str::to_string)));
            }
            wants.sort();
            wants.dedup();
            let button = ["action", "browser_action", "page_action"].iter().any(|k| m.get(*k).is_some());
            let options = m.get("options_page").is_some() || m.get("options_ui").is_some();
            let description = manifest_text(&m, "description", &base);
            let from_store = !appex && dir.join(".chrome-web-store-id").is_file();
            let mut limits = limits(&m, from_store);
            // Apps name the extensions they talk to by their store id, which other folders don't have.
            if !appex && !from_store && wants.iter().any(|w| w == "nativeMessaging") {
                limits.push("talking to its desktop app (that takes the Chrome Web Store's copy)".into());
            }
            let new_tab = m["chrome_url_overrides"]["newtab"].is_string();
            Some(Found { new_tab, name, dir, title, description, version: m["version"].as_str().unwrap_or("").to_string(), wants, print: crate::blocking::hash(&text), button, options, appex, limits })
        })
        .collect();
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

/// extensions.native_apps
pub static NATIVE_APPS: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(true);

/// Something an extension asks Valerie to do with its tabs.
#[derive(Debug, Clone)]
#[cfg_attr(not(target_os = "macos"), allow(dead_code))] // extensions only run on macOS so far
pub enum Ask {
    Activate(u64),
    Close(u64),
    /// Open a tab; `reply` (when not 0) is answered with `opened(reply, tab)`.
    Open { url: String, active: bool, reply: u64 },
    FocusWindow,
    /// Show this extension's popup (by folder name).
    Popup(String),
    /// Its popup closed and nothing in that window has the keyboard: give it back to the page.
    PopupClosed,
    /// chrome.notifications: show this as a notice.
    Notify { name: String, title: String, message: String },
    /// chrome.sidePanel: show this page of the extension in a panel.
    Panel { name: String, url: String },
    /// permissions.request: ask whether it may have these; answer with `permission_answer(reply, allowed)`.
    Permissions { name: String, what: String, reply: u64 },
}

/// The extension an address belongs to (its host), for `webkit-extension://` addresses.
pub fn extension_host(url: &str) -> Option<String> {
    let rest = url.get(..19).filter(|p| p.eq_ignore_ascii_case("webkit-extension://")).map(|_| &url[19..])?;
    Some(rest.split(['/', '?', '#']).next().unwrap_or("").to_ascii_lowercase())
}

/// A tab as extensions see it.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))] // extensions only run on macOS so far
pub struct Seen<'a> {
    pub id: u64,
    pub url: &'a str,
    pub title: &'a str,
    pub loading: bool,
    /// Its WKWebView, when the page is loaded.
    pub view: Option<*mut std::ffi::c_void>,
    /// The tab whose link opened it.
    pub opener: Option<u64>,
}

#[cfg(target_os = "macos")]
pub use mac::*;

#[cfg(target_os = "macos")]
mod mac {
    use objc2::rc::{Retained, Weak};
    use objc2::runtime::{AnyClass, AnyObject};
    use objc2::{msg_send, sel};
    use objc2_foundation::NSString;
    use std::cell::RefCell;

    /// Where a loaded extension came from, for who may talk to a desktop app and how (extensions.native_apps).
    #[derive(Clone)]
    enum Origin {
        /// Inside an installed app: WebKit connects it to that app itself.
        App,
        /// The Chrome Web Store, with its id there.
        Store(String),
        Folder,
    }

    thread_local! {
        static ORIGINS: RefCell<std::collections::HashMap<String, Origin>> = RefCell::new(std::collections::HashMap::new());
        static CONTROLLER: RefCell<Option<Retained<AnyObject>>> = const { RefCell::new(None) };
        static LOGINS: std::cell::Cell<Option<[u8; 16]>> = const { std::cell::Cell::new(None) };
        /// Loaded extensions: (folder name, its WKWebExtensionContext).
        static LOADED: RefCell<Vec<(String, Retained<AnyObject>)>> = const { RefCell::new(Vec::new()) };
        /// Weak handle to the most recently shown action popover, so memory watchdogs never interrupt an open popup.
        static LAST_POPOVER: RefCell<Weak<AnyObject>> = RefCell::new(Weak::default());
        /// The window it showed in.
        static POPOVER_OVER: RefCell<Weak<AnyObject>> = RefCell::new(Weak::default());
        static HEARS_CLOSING: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
    }

    /// extensions.logins_from: the profile whose cookies and site data extensions use. Set before the first one loads.
    pub fn use_logins_of(profile: Option<[u8; 16]>) {
        LOGINS.set(profile);
    }

    /// Whether this macOS can run web extensions.
    pub fn supported() -> bool {
        AnyClass::get(c"WKWebExtensionController").is_some()
    }

    /// Extensions loaded so far (folder names).
    pub fn loaded() -> Vec<String> {
        LOADED.with(|l| l.borrow().iter().map(|(n, _)| n.clone()).collect())
    }

    /// What this app's folder in ~/Library/WebKit is called.
    pub fn webkit_folder() -> Option<String> {
        let id: Option<String> = unsafe {
            let b: *mut AnyObject = msg_send![objc2::class!(NSBundle), mainBundle];
            let id: *mut NSString = msg_send![b, bundleIdentifier];
            (!id.is_null()).then(|| (*id).to_string())
        };
        id.or_else(|| std::env::current_exe().ok()?.file_name().map(|n| n.to_string_lossy().into_owned()))
    }

    /// WebKit on macOS 26 keeps each extension's background service worker and runs that saved copy instead of the
    /// extension's files, and can't replace it, so updates and Valerie's fixes never reach it (Bitwarden's popup spun
    /// forever on a worker saved before them). Drop the saved workers before WebKit starts, so each launch registers the
    /// background afresh from the folder. Only the ServiceWorkers folder goes: the extension's own storage stays.
    pub fn forget_saved_backgrounds() {
        let (Some(home), Some(folder)) = (dirs::home_dir(), webkit_folder()) else { return };
        let root = home.join("Library/WebKit").join(folder);
        let mut dropped = 0;
        // Theirs are in WebKit's own store, or in a profile's since extensions.logins_from.
        let stores = std::fs::read_dir(root.join("WebsiteDataStore")).into_iter().flatten().flatten().map(|s| s.path().join("Origins"));
        for top in stores.chain([root.join("WebsiteData/Default")]).filter_map(|s| std::fs::read_dir(s).ok()).flatten().flatten() {
            for d in std::fs::read_dir(top.path()).into_iter().flatten().flatten() {
                let (origin, workers) = (d.path().join("origin"), d.path().join("ServiceWorkers"));
                let extension = std::fs::read(&origin).is_ok_and(|b| b.windows(16).any(|w| w == b"webkit-extension"));
                if extension && workers.is_dir() && std::fs::remove_dir_all(&workers).is_ok() {
                    dropped += 1;
                }
            }
        }
        if dropped > 0 {
            crate::log::line("extensions", format!("dropped {dropped} saved background worker(s), so backgrounds start from their folders"));
        }
    }

    fn controller() -> Option<Retained<AnyObject>> {
        let cls = AnyClass::get(c"WKWebExtensionController")?;
        CONTROLLER.with(|c| {
            let mut c = c.borrow_mut();
            if c.is_none() {
                // Its own storage per data folder, so a test copy never shares the real one's extension data.
                let id = uuid(&format!("controller:{}", crate::config::data_dir().display()));
                let made: Option<Retained<AnyObject>> = unsafe {
                    let config: *mut AnyObject = msg_send![objc2::class!(WKWebExtensionControllerConfiguration), configurationWithIdentifier: &*id];
                    // Extensions tell browsers apart by user agent; without Safari's they can't (Bitwarden won't start).
                    let ua = crate::platform::safari_user_agent();
                    let name = NSString::from_str(ua.split("(KHTML, like Gecko) ").nth(1).unwrap_or("Safari/605.1.15"));
                    let pages: *mut AnyObject = msg_send![config, webViewConfiguration];
                    let _: () = msg_send![pages, setApplicationNameForUserAgent: &*name];
                    let _: () = msg_send![config, setWebViewConfiguration: pages];
                    if let Some(store) = LOGINS.get().and_then(|id| data_store(id)) {
                        let _: () = msg_send![config, setDefaultWebsiteDataStore: &*store];
                    }
                    let this: objc2::rc::Allocated<AnyObject> = msg_send![cls, alloc];
                    msg_send![this, initWithConfiguration: config]
                };
                if let Some(ctrl) = &made {
                    crate::ext_more::add_to_page_menus();
                    crate::ext_more::watch_shortcuts();
                    let d = bridge::delegate();
                    unsafe {
                        let _: () = msg_send![&**ctrl, setDelegate: &*d];
                    }
                }
                *c = made;
            }
            c.clone()
        })
    }

    thread_local! {
        /// How many of each extension's errors are in the log already.
        static LOGGED: RefCell<std::collections::HashMap<String, usize>> = RefCell::new(std::collections::HashMap::new());
    }

    /// Put errors WebKit noted for extensions (bad manifest entries, failing scripts) in the log, once each.
    pub fn log_errors() {
        let all: Vec<(String, Retained<AnyObject>)> = LOADED.with(|l| l.borrow().clone());
        for (name, ctx) in all {
            unsafe {
                let errors: *mut AnyObject = msg_send![&*ctx, errors];
                let n: usize = if errors.is_null() { 0 } else { msg_send![errors, count] };
                let seen = LOGGED.with_borrow(|l| l.get(&name).copied().unwrap_or(0));
                for i in seen.min(n)..n {
                    let e: *mut AnyObject = msg_send![errors, objectAtIndex: i];
                    crate::log::line("extensions", format!("{name}: {}", describe(e)));
                }
                LOGGED.with_borrow_mut(|l| l.insert(name, n));
            }
        }
    }

    /// The same NSUUID every time for `seed`.
    fn uuid(seed: &str) -> Retained<AnyObject> {
        use sha2::Digest;
        let bytes: [u8; 16] = sha2::Sha256::digest(seed.as_bytes())[..16].try_into().unwrap_or_default();
        unsafe {
            let this: *mut AnyObject = msg_send![objc2::class!(NSUUID), alloc];
            Retained::from_raw(msg_send![this, initWithUUIDBytes: bytes.as_ptr()]).expect("NSUUID")
        }
    }

    /// Loaded extensions: (folder name, context).
    pub fn contexts() -> Vec<(String, Retained<AnyObject>)> {
        LOADED.with(|l| l.borrow().clone())
    }

    /// The folder name of a loaded extension's context.
    fn name_of(ctx: *mut AnyObject) -> Option<String> {
        LOADED.with(|l| l.borrow().iter().find(|(_, c)| std::ptr::eq(Retained::as_ptr(c), ctx)).map(|(n, _)| n.clone()))
    }

    pub use bridge::{connect, menu_items_for_view, opened, permission_answer, sync};

    /// Valerie's one window and its tabs, as WebKit's extension engine asks about them: without this, extensions can't
    /// tell which page you're on (`tabs.query`), message it, or open and close tabs.
    mod bridge {
        use super::{name_of, Origin, CONTROLLER, ORIGINS};
        use crate::extensions::{Ask, Seen};
        use block2::Block;
        use objc2::rc::{Retained, Weak};
        use objc2::runtime::{AnyClass, AnyObject, AnyProtocol, NSObject, NSObjectProtocol, Sel};
        use objc2::{define_class, msg_send, sel, ClassType, DefinedClass, MainThreadMarker, MainThreadOnly};
        use objc2_foundation::{NSArray, NSString};
        use std::cell::{Cell, RefCell};
        use std::collections::HashMap;

        pub struct TabIvars {
            id: u64,
            url: RefCell<String>,
            title: RefCell<String>,
            loading: Cell<bool>,
            view: RefCell<Weak<AnyObject>>,
            opener: Option<u64>,
        }

        type Done = Block<dyn Fn(*mut AnyObject)>;
        type DoneWith = Block<dyn Fn(*mut AnyObject, *mut AnyObject)>;

        thread_local! {
            static SEND: RefCell<Option<Box<dyn Fn(Ask)>>> = const { RefCell::new(None) };
            static WINDOW: RefCell<Option<Retained<ExtWindow>>> = const { RefCell::new(None) };
            static DELEGATE: RefCell<Option<Retained<Delegate>>> = const { RefCell::new(None) };
            static TABS: RefCell<Vec<Retained<ExtTab>>> = const { RefCell::new(Vec::new()) };
            static ACTIVE: Cell<Option<u64>> = const { Cell::new(None) };
            /// New-tab requests waiting for the tab (`Ask::Open`'s `reply`).
            static WAITING: RefCell<HashMap<u64, block2::RcBlock<dyn Fn(*mut AnyObject, *mut AnyObject)>>> = RefCell::new(HashMap::new());
            static NEXT: Cell<u64> = const { Cell::new(1) };
            /// Permission questions waiting for an answer: what was asked, and where the answer goes.
            static PROMPTS: RefCell<HashMap<u64, (Retained<AnyObject>, block2::RcBlock<dyn Fn(*mut AnyObject, *mut AnyObject)>)>> = RefCell::new(HashMap::new());
        }

        fn prompt(ctx: *mut AnyObject, asked: *mut AnyObject, what: Vec<String>, done: &DoneWith) {
            let (Some(name), Some(asked)) = (name_of(ctx), unsafe { Retained::retain(asked) }) else {
                let none: Retained<AnyObject> = unsafe { msg_send![objc2::class!(NSSet), set] };
                return done.call((Retained::as_ptr(&none) as *mut AnyObject, std::ptr::null_mut()));
            };
            let reply = NEXT.get();
            NEXT.set(reply + 1);
            PROMPTS.with_borrow_mut(|p| p.insert(reply, (asked, done.copy())));
            ask(Ask::Permissions { name, what: what.join(", "), reply });
        }

        /// The answer to an `Ask::Permissions`.
        pub fn permission_answer(reply: u64, allowed: bool) {
            let Some((asked, done)) = PROMPTS.with_borrow_mut(|p| p.remove(&reply)) else { return };
            let none: Retained<AnyObject> = unsafe { msg_send![objc2::class!(NSSet), set] };
            let set = if allowed { Retained::as_ptr(&asked) } else { Retained::as_ptr(&none) };
            done.call((set as *mut AnyObject, std::ptr::null_mut()));
        }

        /// Every extension's right-click items for the page in `view` (a WKWebView).
        pub fn menu_items_for_view(view: *mut AnyObject) -> Vec<*mut AnyObject> {
            let tab = TABS.with_borrow(|t| t.iter().find(|x| x.ivars().view.borrow().load().is_some_and(|v| std::ptr::eq(Retained::as_ptr(&v), view))).cloned());
            let Some(tab) = tab else { return vec![] };
            let mut out = Vec::new();
            for (_, ctx) in super::contexts() {
                unsafe {
                    let items: *mut AnyObject = msg_send![&*ctx, menuItemsForTab: &*tab];
                    let n: usize = if items.is_null() { 0 } else { msg_send![items, count] };
                    out.extend((0..n).map(|i| -> *mut AnyObject { msg_send![items, objectAtIndex: i] }));
                }
            }
            out
        }

        /// The extension's name and store id, if it may talk to the desktop apps that name it.
        fn store_id(ctx: *mut AnyObject) -> Result<(String, String), &'static str> {
            let name = name_of(ctx).ok_or("that extension isn't loaded")?;
            if !crate::extensions::NATIVE_APPS.load(std::sync::atomic::Ordering::Relaxed) {
                return Err("extensions don't talk to desktop apps here (extensions.native_apps)");
            }
            match ORIGINS.with_borrow(|o| o.get(&name).cloned()) {
                Some(Origin::Store(id)) => Ok((name, id)),
                _ => Err("only extensions from the Chrome Web Store can talk to desktop apps"),
            }
        }

        pub(super) fn ask(a: Ask) {
            SEND.with_borrow(|s| match s {
                Some(f) => f(a),
                None => crate::log::line("extensions", format!("nobody to ask: {a:?}")),
            });
        }

        /// The tab extensions are told you're on. WebKit (before 2026) shows extensions no tabs at all unless the active
        /// one is among them, so when yours isn't a loaded page, the first loaded one stands in.
        fn active_tab() -> Option<Retained<ExtTab>> {
            TABS.with_borrow(|t| ACTIVE.get().and_then(|id| t.iter().find(|x| x.ivars().id == id)).or_else(|| t.first()).cloned())
        }

        fn window() -> Retained<ExtWindow> {
            WINDOW.with_borrow_mut(|w| {
                w.get_or_insert_with(|| {
                    let mtm = MainThreadMarker::new().expect("extensions run on the main thread");
                    let this = ExtWindow::alloc(mtm).set_ivars(());
                    unsafe { msg_send![super(this), init] }
                })
                .clone()
            })
        }

        /// Tell the engine it can rely on these objects being what WebKit's protocols describe.
        fn conform(cls: &AnyClass, protocol: &std::ffi::CStr) {
            if let Some(p) = AnyProtocol::get(protocol) {
                unsafe { objc2::ffi::class_addProtocol(cls as *const AnyClass as *mut AnyClass, p) };
            }
        }

        pub(super) fn delegate() -> Retained<Delegate> {
            DELEGATE.with_borrow_mut(|d| {
                d.get_or_insert_with(|| {
                    let mtm = MainThreadMarker::new().expect("extensions run on the main thread");
                    conform(ExtTab::class(), c"WKWebExtensionTab");
                    conform(ExtWindow::class(), c"WKWebExtensionWindow");
                    conform(Delegate::class(), c"WKWebExtensionControllerDelegate");
                    let this = Delegate::alloc(mtm).set_ivars(());
                    unsafe { msg_send![super(this), init] }
                })
                .clone()
            })
        }

        /// Where requests from extensions go (Valerie's event loop).
        pub fn connect(send: impl Fn(Ask) + 'static) {
            SEND.set(Some(Box::new(send)));
        }

        /// A tab asked for with `Ask::Open` is open (`tab` 0: it couldn't be).
        pub fn opened(reply: u64, tab: u64) {
            let Some(done) = WAITING.with_borrow_mut(|w| w.remove(&reply)) else { return };
            let t = TABS.with_borrow(|t| t.iter().find(|x| x.ivars().id == tab).cloned());
            let ptr = t.as_ref().map_or(std::ptr::null_mut(), |t| Retained::as_ptr(t) as *mut AnyObject);
            done.call((ptr, std::ptr::null_mut()));
        }

        /// Bring the engine up to date with Valerie's tabs (cheap when nothing changed). Does nothing until an
        /// extension is loaded.
        pub fn sync(seen: &[Seen], active: Option<u64>) {
            let Some(ctrl) = CONTROLLER.with_borrow(|c| c.clone()) else { return };
            let mtm = MainThreadMarker::new().expect("extensions run on the main thread");
            let win = window();
            let old: Vec<Retained<ExtTab>> = TABS.with_borrow(|t| t.clone());
            let mut now = Vec::with_capacity(seen.len());
            let (mut added, mut changed) = (Vec::new(), Vec::new());
            for s in seen {
                let view: Option<Retained<AnyObject>> = s.view.and_then(|p| unsafe { Retained::retain(p.cast::<AnyObject>()) });
                match old.iter().find(|t| t.ivars().id == s.id) {
                    Some(t) => {
                        let iv = t.ivars();
                        let mut what = 0usize;
                        if *iv.url.borrow() != s.url {
                            iv.url.replace(s.url.to_string());
                            what |= 1 << 8;
                        }
                        if *iv.title.borrow() != s.title {
                            iv.title.replace(s.title.to_string());
                            what |= 1 << 7;
                        }
                        let same_view = iv.view.borrow().load().map(|v| Retained::as_ptr(&v)) == view.as_ref().map(Retained::as_ptr);
                        if !same_view {
                            iv.view.replace(view.as_ref().map(|v| Weak::from_retained(v)).unwrap_or_default());
                            what |= 1 << 1 | 1 << 8;
                        }
                        if iv.loading.get() != s.loading {
                            iv.loading.set(s.loading);
                            what |= 1 << 1;
                        }
                        if what != 0 {
                            changed.push((t.clone(), what));
                        }
                        now.push(t.clone());
                    }
                    None => {
                        let iv = TabIvars {
                            id: s.id,
                            url: RefCell::new(s.url.to_string()),
                            title: RefCell::new(s.title.to_string()),
                            loading: Cell::new(s.loading),
                            view: RefCell::new(view.as_ref().map(|v| Weak::from_retained(v)).unwrap_or_default()),
                            opener: s.opener,
                        };
                        let this = ExtTab::alloc(mtm).set_ivars(iv);
                        let t: Retained<ExtTab> = unsafe { msg_send![super(this), init] };
                        added.push(t.clone());
                        now.push(t);
                    }
                }
            }
            let gone: Vec<Retained<ExtTab>> = old.iter().filter(|t| !now.iter().any(|n| n.ivars().id == t.ivars().id)).cloned().collect();
            let before = active_tab();
            TABS.set(now);
            let first = ACTIVE.get().is_none() && old.is_empty();
            ACTIVE.set(active);
            unsafe {
                if first {
                    let _: () = msg_send![&*ctrl, didOpenWindow: &*win];
                    let _: () = msg_send![&*ctrl, didFocusWindow: &*win];
                }
                for t in &gone {
                    let _: () = msg_send![&*ctrl, didCloseTab: &**t, windowIsClosing: false];
                }
                for t in &added {
                    let _: () = msg_send![&*ctrl, didOpenTab: &**t];
                }
                for (t, what) in &changed {
                    let _: () = msg_send![&*ctrl, didChangeTabProperties: *what, forTab: &**t];
                }
                let after = active_tab();
                if after.as_ref().map(|t| t.ivars().id) != before.as_ref().map(|t| t.ivars().id) {
                    if let Some(a) = &after {
                        let prev = before.as_ref().filter(|b| !gone.iter().any(|g| g.ivars().id == b.ivars().id));
                        let prev: *const AnyObject = prev.map_or(std::ptr::null(), |p| Retained::as_ptr(p).cast());
                        let _: () = msg_send![&*ctrl, didActivateTab: &**a, previousActiveTab: prev];
                    }
                }
            }
        }

        /// The tab object WebKit holds for `tab` (to tie a popup to the page it's about).
        pub fn tab_object(tab: Option<u64>) -> *mut AnyObject {
            let t = tab.and_then(|id| TABS.with_borrow(|t| t.iter().find(|x| x.ivars().id == id).cloned()));
            t.map_or(std::ptr::null_mut(), |t| Retained::as_ptr(&t) as *mut AnyObject)
        }

        fn url_string(url: *mut AnyObject) -> Option<String> {
            if url.is_null() {
                return None;
            }
            let s: *mut NSString = unsafe { msg_send![url, absoluteString] };
            (!s.is_null()).then(|| unsafe { (*s).to_string() })
        }

        define_class!(
            #[unsafe(super(NSObject))]
            #[thread_kind = MainThreadOnly]
            #[name = "ValerieExtensionTab"]
            #[ivars = TabIvars]
            pub struct ExtTab;

            impl ExtTab {
                #[unsafe(method_id(windowForWebExtensionContext:))]
                fn window_for(&self, _ctx: *mut AnyObject) -> Option<Retained<AnyObject>> {
                    Some(window().into_super().into())
                }

                #[unsafe(method_id(webViewForWebExtensionContext:))]
                fn web_view(&self, _ctx: *mut AnyObject) -> Option<Retained<AnyObject>> {
                    self.ivars().view.borrow().load()
                }

                #[unsafe(method_id(parentTabForWebExtensionContext:))]
                fn parent(&self, _ctx: *mut AnyObject) -> Option<Retained<ExtTab>> {
                    self.ivars().opener.and_then(|id| TABS.with_borrow(|t| t.iter().find(|x| x.ivars().id == id).cloned()))
                }

                #[unsafe(method_id(titleForWebExtensionContext:))]
                fn title(&self, _ctx: *mut AnyObject) -> Option<Retained<NSString>> {
                    Some(NSString::from_str(&self.ivars().title.borrow()))
                }

                #[unsafe(method_id(urlForWebExtensionContext:))]
                fn url(&self, _ctx: *mut AnyObject) -> Option<Retained<AnyObject>> {
                    let s = NSString::from_str(&self.ivars().url.borrow());
                    unsafe { msg_send![objc2::class!(NSURL), URLWithString: &*s] }
                }

                #[unsafe(method(isLoadingCompleteForWebExtensionContext:))]
                fn loaded(&self, _ctx: *mut AnyObject) -> bool {
                    !self.ivars().loading.get()
                }

                #[unsafe(method(isSelectedForWebExtensionContext:))]
                fn selected(&self, _ctx: *mut AnyObject) -> bool {
                    active_tab().is_some_and(|a| a.ivars().id == self.ivars().id)
                }

                #[unsafe(method(activateForWebExtensionContext:completionHandler:))]
                fn activate(&self, _ctx: *mut AnyObject, done: &Done) {
                    ask(Ask::Activate(self.ivars().id));
                    done.call((std::ptr::null_mut(),));
                }

                #[unsafe(method(closeForWebExtensionContext:completionHandler:))]
                fn close(&self, _ctx: *mut AnyObject, done: &Done) {
                    ask(Ask::Close(self.ivars().id));
                    done.call((std::ptr::null_mut(),));
                }
            }

            unsafe impl NSObjectProtocol for ExtTab {}
        );

        define_class!(
            #[unsafe(super(NSObject))]
            #[thread_kind = MainThreadOnly]
            #[name = "ValerieExtensionWindow"]
            pub struct ExtWindow;

            impl ExtWindow {
                #[unsafe(method_id(tabsForWebExtensionContext:))]
                fn tabs(&self, _ctx: *mut AnyObject) -> Retained<NSArray<ExtTab>> {
                    TABS.with_borrow(|t| NSArray::from_retained_slice(t))
                }

                #[unsafe(method_id(activeTabForWebExtensionContext:))]
                fn active(&self, _ctx: *mut AnyObject) -> Option<Retained<ExtTab>> {
                    active_tab()
                }

                #[unsafe(method(windowTypeForWebExtensionContext:))]
                fn kind(&self, _ctx: *mut AnyObject) -> isize {
                    0
                }

                #[unsafe(method(windowStateForWebExtensionContext:))]
                fn state(&self, _ctx: *mut AnyObject) -> isize {
                    0
                }

                #[unsafe(method(isPrivateForWebExtensionContext:))]
                fn private(&self, _ctx: *mut AnyObject) -> bool {
                    false
                }

                #[unsafe(method(focusForWebExtensionContext:completionHandler:))]
                fn focus(&self, _ctx: *mut AnyObject, done: &Done) {
                    ask(Ask::FocusWindow);
                    done.call((std::ptr::null_mut(),));
                }
            }

            unsafe impl NSObjectProtocol for ExtWindow {}
        );

        define_class!(
            #[unsafe(super(NSObject))]
            #[thread_kind = MainThreadOnly]
            #[name = "ValerieExtensionDelegate"]
            pub struct Delegate;

            impl Delegate {
                // WebKit connects an app's own extension to its app by itself, but only while nobody here offers to do it.
                #[unsafe(method(respondsToSelector:))]
                fn responds(&self, what: Sel) -> bool {
                    let native = what == sel!(webExtensionController:sendMessage:toApplicationWithIdentifier:forExtensionContext:replyHandler:)
                        || what == sel!(webExtensionController:connectUsingMessagePort:forExtensionContext:completionHandler:);
                    let app_does = native && ORIGINS.with_borrow(|o| o.values().any(|o| matches!(o, Origin::App)));
                    !app_does && unsafe { msg_send![super(self), respondsToSelector: what] }
                }

                #[unsafe(method(webExtensionController:connectUsingMessagePort:forExtensionContext:completionHandler:))]
                fn connect_app(&self, _c: *mut AnyObject, port: *mut AnyObject, ctx: *mut AnyObject, done: &Done) {
                    let r = store_id(ctx).map_err(crate::native_host::error).and_then(|(name, id)| crate::native_host::connect(&name, &id, port));
                    done.call((r.as_ref().err().map_or(std::ptr::null_mut(), |e| Retained::as_ptr(e) as *mut AnyObject),));
                }

                #[unsafe(method(webExtensionController:sendMessage:toApplicationWithIdentifier:forExtensionContext:replyHandler:))]
                fn message_app(&self, _c: *mut AnyObject, message: *mut AnyObject, app: *mut NSString, ctx: *mut AnyObject, reply: &DoneWith) {
                    let app = unsafe { app.as_ref() }.map(|a| a.to_string()).unwrap_or_default();
                    match store_id(ctx) {
                        Ok((name, id)) => crate::native_host::send_once(&name, &id, &app, message, reply.copy()),
                        Err(why) => reply.call((std::ptr::null_mut(), Retained::as_ptr(&crate::native_host::error(why)) as *mut AnyObject)),
                    }
                }

                #[unsafe(method_id(webExtensionController:openWindowsForExtensionContext:))]
                fn windows(&self, _c: *mut AnyObject, _ctx: *mut AnyObject) -> Retained<NSArray<ExtWindow>> {
                    NSArray::from_retained_slice(&[window()])
                }

                #[unsafe(method_id(webExtensionController:focusedWindowForExtensionContext:))]
                fn focused(&self, _c: *mut AnyObject, _ctx: *mut AnyObject) -> Option<Retained<ExtWindow>> {
                    Some(window())
                }

                #[unsafe(method(webExtensionController:openNewTabUsingConfiguration:forExtensionContext:completionHandler:))]
                fn new_tab(&self, _c: *mut AnyObject, config: *mut AnyObject, ctx: *mut AnyObject, done: &DoneWith) {
                    let url: *mut AnyObject = unsafe { msg_send![config, url] };
                    // The shim asking Valerie for something Chrome has and WebKit doesn't (src/ext_more.rs).
                    if let (Some(u), Some(name)) = (url_string(url).filter(|u| u.starts_with(crate::ext_more::ADDRESS)), name_of(ctx)) {
                        let answer = crate::ext_more::answer(&name, ctx, &u, &ask);
                        let e = crate::ext_more::reply(&answer);
                        done.call((std::ptr::null_mut(), Retained::as_ptr(&e) as *mut AnyObject));
                        return;
                    }
                    let active: bool = unsafe { msg_send![config, shouldBeActive] };
                    let reply = NEXT.get();
                    NEXT.set(reply + 1);
                    WAITING.with_borrow_mut(|w| w.insert(reply, done.copy()));
                    ask(Ask::Open { url: url_string(url).unwrap_or_else(|| "about:blank".into()), active, reply });
                }

                // A "window" of its own becomes tabs in Valerie's window.
                #[unsafe(method(webExtensionController:openNewWindowUsingConfiguration:forExtensionContext:completionHandler:))]
                fn new_window(&self, _c: *mut AnyObject, config: *mut AnyObject, _ctx: *mut AnyObject, done: &DoneWith) {
                    let urls: *mut AnyObject = unsafe { msg_send![config, tabURLs] };
                    let n: usize = if urls.is_null() { 0 } else { unsafe { msg_send![urls, count] } };
                    for i in 0..n {
                        let u: *mut AnyObject = unsafe { msg_send![urls, objectAtIndex: i] };
                        if let Some(url) = url_string(u) {
                            ask(Ask::Open { url, active: i == 0, reply: 0 });
                        }
                    }
                    let w = window();
                    done.call((Retained::as_ptr(&w) as *mut AnyObject, std::ptr::null_mut()));
                }

                #[unsafe(method(webExtensionController:presentPopupForAction:forExtensionContext:completionHandler:))]
                fn popup(&self, _c: *mut AnyObject, _action: *mut AnyObject, ctx: *mut AnyObject, done: &Done) {
                    match name_of(ctx) {
                        Some(name) => ask(Ask::Popup(name)),
                        None => crate::log::line("extensions", "a popup from an extension that isn't loaded"),
                    }
                    done.call((std::ptr::null_mut(),));
                }

                // permissions.request and optional host access: Valerie asks you.
                #[unsafe(method(webExtensionController:promptForPermissions:inTab:forExtensionContext:completionHandler:))]
                fn prompt_permissions(&self, _c: *mut AnyObject, perms: *mut AnyObject, _tab: *mut AnyObject, ctx: *mut AnyObject, done: &DoneWith) {
                    let what = unsafe { super::set_items(perms) }.into_iter().filter_map(|p| unsafe { (p as *mut NSString).as_ref() }.map(|s| s.to_string())).collect();
                    prompt(ctx, perms, what, done);
                }

                #[unsafe(method(webExtensionController:promptForPermissionToAccessURLs:inTab:forExtensionContext:completionHandler:))]
                fn prompt_urls(&self, _c: *mut AnyObject, urls: *mut AnyObject, _tab: *mut AnyObject, ctx: *mut AnyObject, done: &DoneWith) {
                    let what = unsafe { super::set_items(urls) }.into_iter().filter_map(url_string).collect();
                    prompt(ctx, urls, what, done);
                }

                #[unsafe(method(webExtensionController:promptForPermissionMatchPatterns:inTab:forExtensionContext:completionHandler:))]
                fn prompt_patterns(&self, _c: *mut AnyObject, patterns: *mut AnyObject, _tab: *mut AnyObject, ctx: *mut AnyObject, done: &DoneWith) {
                    let what = unsafe { super::set_items(patterns) }
                        .into_iter()
                        .filter_map(|p| unsafe {
                            let s: *mut NSString = msg_send![p, string];
                            s.as_ref().map(|s| s.to_string())
                        })
                        .collect();
                    prompt(ctx, patterns, what, done);
                }
            }

            unsafe impl NSObjectProtocol for Delegate {}
        );
    }

    /// Load an extension folder; `done` gets an error message when it can't be.
    pub fn load(name: String, dir: &std::path::Path, appex: bool, inspectable: bool, done: impl FnOnce(Result<(), String>) + 'static) {
        let (Some(ctrl), Some(ext_cls)) = (controller(), AnyClass::get(c"WKWebExtension")) else {
            return done(Err("this macOS can't run browser extensions (it needs macOS 15.4 or later)".into()));
        };
        if LOADED.with(|l| l.borrow().iter().any(|(n, _)| *n == name)) {
            return done(Ok(()));
        }
        // An app extension is opened as a bundle, so WebKit can reach the app that contains it (native messaging).
        let bundle: Option<Retained<AnyObject>> = if appex {
            let path = NSString::from_str(&std::fs::canonicalize(dir).unwrap_or_else(|_| dir.to_path_buf()).to_string_lossy());
            unsafe { msg_send![objc2::class!(NSBundle), bundleWithPath: &*path] }
        } else {
            None
        };
        if appex && bundle.is_none() {
            return done(Err("couldn't open the extension's app bundle".into()));
        }
        // Chrome Web Store folders carry ui/extension-shim.js (chrome_store::prepare).
        let store = std::fs::read_to_string(dir.join(".chrome-web-store-id")).ok().filter(|_| !appex);
        let shimmed = store.is_some();
        let origin = match store.as_deref().and_then(crate::chrome_store::extension_id) {
            _ if appex => Origin::App,
            Some(id) => Origin::Store(id),
            None => Origin::Folder,
        };
        ORIGINS.with_borrow_mut(|o| o.insert(name.clone(), origin));
        let once = RefCell::new(Some((done, name, ctrl)));
        let block = block2::RcBlock::new(move |ext: *mut AnyObject, err: *mut AnyObject| {
            let Some((done, name, ctrl)) = once.borrow_mut().take() else { return };
            if ext.is_null() {
                let why = unsafe { describe(err) };
                return done(Err(why));
            }
            unsafe {
                let ctx_cls = AnyClass::get(c"WKWebExtensionContext").unwrap();
                let ctx: Option<Retained<AnyObject>> = msg_send![ctx_cls, contextForExtension: ext];
                let Some(ctx) = ctx else { return done(Err("couldn't make a context for it".into())) };
                // Grant what it asks for: the user allowed it before it got here.
                let perms: *mut AnyObject = msg_send![ext, requestedPermissions];
                for p in set_items(perms) {
                    let _: () = msg_send![&*ctx, setPermissionStatus: 3isize, forPermission: p];
                }
                let patterns: *mut AnyObject = msg_send![ext, allRequestedMatchPatterns];
                for p in set_items(patterns) {
                    let _: () = msg_send![&*ctx, setPermissionStatus: 3isize, forMatchPattern: p];
                }
                // WebKit keeps an extension's storage under its identifier, which is random unless set: the same one every
                // launch keeps what it saved (a password manager's sign-in, say).
                let id: Retained<NSString> = msg_send![&*uuid(&format!("extension:{name}")), UUIDString];
                let _: () = msg_send![&*ctx, setUniqueIdentifier: &*id];
                let base = NSString::from_str(&format!("webkit-extension://{id}/"));
                let base: *mut AnyObject = msg_send![objc2::class!(NSURL), URLWithString: &*base];
                let _: () = msg_send![&*ctx, setBaseURL: base];
                // extensions.web_inspector: Safari's Develop menu can open its popup, pages and background.
                if inspectable {
                    let _: () = msg_send![&*ctx, setInspectable: true];
                    let _: () = msg_send![&*ctx, setInspectionName: &*NSString::from_str(&name)];
                }
                let mut error: *mut AnyObject = std::ptr::null_mut();
                let ok: bool = msg_send![&*ctrl, loadExtensionContext: &*ctx, error: &mut error];
                if !ok {
                    return done(Err(describe(error)));
                }
                // Start its background now, and say in the log when WebKit can't (its pages then wait on it forever).
                let has_bg: bool = msg_send![ext, hasBackgroundContent];
                if has_bg {
                    let who = name.clone();
                    let started = block2::RcBlock::new(move |err: *mut AnyObject| {
                        let what = if err.is_null() { "background started".to_string() } else { format!("background didn't start: {}", describe(err)) };
                        crate::log::line("extensions", format!("{who}: {what}"));
                    });
                    let _: () = msg_send![&*ctx, loadBackgroundContentWithCompletionHandler: &*started];
                }
                crate::ext_more::loaded(&name, Retained::as_ptr(&ctx) as *mut AnyObject, shimmed);
                LOADED.with(|l| l.borrow_mut().push((name, ctx)));
                done(Ok(()))
            }
        });
        unsafe {
            if let Some(bundle) = &bundle {
                let _: () = msg_send![ext_cls, extensionWithAppExtensionBundle: &**bundle, completionHandler: &*block];
            } else {
                let path = NSString::from_str(&dir.to_string_lossy());
                let url: *mut AnyObject = msg_send![objc2::class!(NSURL), fileURLWithPath: &*path, isDirectory: true];
                let _: () = msg_send![ext_cls, extensionWithResourceBaseURL: url, completionHandler: &*block];
            }
        }
    }

    /// Stop a loaded extension. Pages built while it ran need rebuilding to lose what it already put in them.
    pub fn unload(name: &str) -> Result<(), String> {
        let Some(i) = LOADED.with(|l| l.borrow().iter().position(|(n, _)| n == name)) else { return Ok(()) };
        let ctrl = controller().ok_or("this macOS can't run browser extensions")?;
        let ctx = LOADED.with(|l| l.borrow()[i].1.clone());
        let mut error: *mut AnyObject = std::ptr::null_mut();
        unsafe {
            let ok: bool = msg_send![&*ctrl, unloadExtensionContext: &*ctx, error: &mut error];
            if !ok {
                return Err(describe(error));
            }
        }
        LOADED.with(|l| l.borrow_mut().remove(i));
        ORIGINS.with_borrow_mut(|o| o.remove(name));
        crate::ext_more::forget(name);
        Ok(())
    }

    unsafe fn set_items(set: *mut AnyObject) -> Vec<*mut AnyObject> {
        if set.is_null() {
            return vec![];
        }
        let all: *mut AnyObject = msg_send![set, allObjects];
        let n: usize = msg_send![all, count];
        (0..n).map(|i| msg_send![all, objectAtIndex: i]).collect()
    }

    unsafe fn describe(err: *mut AnyObject) -> String {
        if err.is_null() {
            return "it couldn't be loaded".into();
        }
        let d: *mut NSString = msg_send![err, localizedDescription];
        if d.is_null() { "it couldn't be loaded".into() } else { (*d).to_string() }
    }

    /// A profile's cookies and site data.
    fn data_store(profile_id: [u8; 16]) -> Option<Retained<AnyObject>> {
        unsafe {
            let uuid: *mut AnyObject = msg_send![objc2::class!(NSUUID), alloc];
            let uuid: *mut AnyObject = msg_send![uuid, initWithUUIDBytes: profile_id.as_ptr()];
            let store: *mut AnyObject = msg_send![objc2::class!(WKWebsiteDataStore), dataStoreForIdentifier: uuid];
            let _: () = msg_send![uuid, release];
            Retained::retain(store)
        }
    }

    /// A configuration for a new page that has the extensions in it, using the profile's storage. None when no
    /// extension is loaded (pages are then built the usual way).
    pub fn page_configuration(profile_id: [u8; 16]) -> Option<Retained<AnyObject>> {
        if LOADED.with(|l| l.borrow().is_empty()) {
            return None;
        }
        let ctrl = controller()?;
        unsafe {
            let config: Retained<AnyObject> = msg_send![objc2::class!(WKWebViewConfiguration), new];
            let store = data_store(profile_id)?;
            let _: () = msg_send![&*config, setWebsiteDataStore: &*store];
            let _: () = msg_send![&*config, setWebExtensionController: &*ctrl];
            Some(config)
        }
    }

    /// macOS leaves the keyboard with nothing once a popup closes, so keys did nothing until you clicked.
    fn hear_closing() {
        if HEARS_CLOSING.replace(true) {
            return;
        }
        let closed = block2::RcBlock::new(|_: *mut AnyObject| {
            let Some(w) = POPOVER_OVER.with_borrow(|w| w.load()) else { return };
            let has: *mut AnyObject = unsafe { msg_send![&*w, firstResponder] };
            if has.is_null() || std::ptr::eq(has, &*w) {
                bridge::ask(super::Ask::PopupClosed);
            }
        });
        let none = std::ptr::null_mut::<AnyObject>();
        unsafe {
            let center: *mut AnyObject = msg_send![objc2::class!(NSNotificationCenter), defaultCenter];
            let name = NSString::from_str("NSPopoverDidCloseNotification");
            let _: *mut AnyObject = msg_send![center, addObserverForName: &*name, object: none, queue: none, usingBlock: &*closed];
        }
    }

    /// As in Chrome and Safari, unless the popup's page uses the key itself. The timer lets the page's own listeners go first.
    const ESCAPE_CLOSES: &str = "window.__valerieEscape || (window.__valerieEscape = 1, addEventListener('keydown', (e) => { \
        if (e.key === 'Escape' && !e.isComposing) setTimeout(() => e.defaultPrevented || window.close()); }, true)), 0";

    fn context(name: &str) -> Option<Retained<AnyObject>> {
        LOADED.with(|l| l.borrow().iter().find(|(n, _)| n == name).map(|(_, c)| c.clone()))
    }

    /// Look up a loaded extension's WKWebExtensionContext by folder name.
    pub fn context_for(name: &str) -> Option<Retained<AnyObject>> {
        context(name)
    }

    /// Whether an extension's toolbar popup or side panel is currently visible on screen.
    pub fn any_popup_open() -> bool {
        if crate::ext_more::any_panel_open() {
            return true;
        }
        LAST_POPOVER.with_borrow(|w| w.load().is_some_and(|p| unsafe { msg_send![&*p, isShown] }))
    }

    /// The configuration a page of a loaded extension must be built with (WebKit refuses extension pages in any other).
    pub fn page_configuration_for(url: &str) -> Option<Retained<AnyObject>> {
        let (_, ctx) = owner(url)?;
        unsafe { msg_send![&*ctx, webViewConfiguration] }
    }

    /// The folder name of the extension that an address belongs to.
    pub fn of(url: &str) -> Option<String> {
        owner(url).map(|(name, _)| name)
    }

    fn owner(url: &str) -> Option<(String, Retained<AnyObject>)> {
        let host = super::extension_host(url)?;
        LOADED.with(|l| {
            l.borrow().iter().find(|(_, c)| unsafe {
                let id: *mut NSString = msg_send![&**c, uniqueIdentifier];
                !id.is_null() && (*id).to_string().eq_ignore_ascii_case(&host)
            }).cloned()
        })
    }

    /// The extension's options page address, if it has one.
    pub fn options_url(name: &str) -> Option<String> {
        let ctx = context(name)?;
        address(unsafe { msg_send![&*ctx, optionsPageURL] })
    }

    /// The page it shows in new tabs, if it has one.
    pub fn new_tab_url(name: &str) -> Option<String> {
        let ctx = context(name)?;
        address(unsafe { msg_send![&*ctx, overrideNewTabPageURL] })
    }

    fn address(url: *mut AnyObject) -> Option<String> {
        if url.is_null() {
            return None;
        }
        unsafe {
            let s: *mut NSString = msg_send![url, absoluteString];
            (!s.is_null()).then(|| (*s).to_string())
        }
    }

    /// Show the extension's side panel page `url` next to `x, y` in the view, `height` points tall.
    pub fn show_panel(name: &str, url: &str, view: *mut AnyObject, x: f64, y: f64, height: f64) {
        if let Some(ctx) = context(name) {
            crate::ext_more::show_panel(name, Retained::as_ptr(&ctx) as *mut AnyObject, url, view, x, y, height);
        }
    }

    /// Show the extension's popup for the `active` tab next to `x, y` in the view.
    /// `pressed`: you pressed its button, which also closes a popup that shows. WebKit hears about it, so the extension may
    /// use the page (activeTab), loads the popup afresh and asks to show it; without that it keeps the old one for ever.
    pub fn show_action(name: &str, active: Option<u64>, view: *mut AnyObject, x: f64, y: f64, pressed: bool) -> Result<(), String> {
        let ctx = context(name).ok_or("that extension isn't loaded")?;
        let tab = bridge::tab_object(active);
        unsafe {
            let action: *mut AnyObject = msg_send![&*ctx, actionForTab: tab];
            if action.is_null() {
                return Err("it has no button".into());
            }
            let popup: bool = msg_send![action, presentsPopup];
            if pressed {
                if popup {
                    // Asking for the popover loads the popup, so only ask when one shows.
                    let popover: Option<Retained<AnyObject>> = if any_popup_open() { msg_send![action, popupPopover] } else { None };
                    let shown = popover.filter(|p| msg_send![&**p, isShown]);
                    // Also when it doesn't show: WebKit opens nothing while it believes that one does.
                    if msg_send![action, respondsToSelector: sel!(closePopup)] {
                        let _: () = msg_send![action, closePopup];
                    }
                    if let Some(p) = shown {
                        if msg_send![&*p, isShown] {
                            let _: () = msg_send![&*p, close];
                        }
                        return Ok(());
                    }
                }
                let _: () = msg_send![&*ctx, performActionForTab: tab];
                return Ok(());
            }
            let popover: *mut AnyObject = if popup { msg_send![action, popupPopover] } else { std::ptr::null_mut() };
            if popover.is_null() {
                return Err("its popup couldn't be opened".into());
            }
            if msg_send![popover, isShown] {
                return Ok(());
            }
            let rect = objc2_foundation::NSRect::new(objc2_foundation::NSPoint::new(x, y), objc2_foundation::NSSize::new(1.0, 1.0));
            // NSRectEdgeMinY: below the point in a flipped view.
            let _: () = msg_send![popover, showRelativeToRect: rect, ofView: view, preferredEdge: 1usize];
            if let Some(p) = Retained::retain(popover) {
                LAST_POPOVER.set(Weak::from_retained(&p));
            }
            let over: *mut AnyObject = msg_send![view, window];
            POPOVER_OVER.set(Retained::retain(over).map(|w| Weak::from_retained(&w)).unwrap_or_default());
            hear_closing();
            let page: *mut AnyObject = msg_send![action, popupWebView];
            if !page.is_null() {
                let _: () = msg_send![page, evaluateJavaScript: &*NSString::from_str(ESCAPE_CLOSES), completionHandler: std::ptr::null_mut::<AnyObject>()];
            }
        }
        Ok(())
    }
}

#[cfg(not(target_os = "macos"))]
mod other {
    pub fn supported() -> bool {
        false
    }
    pub fn loaded() -> Vec<String> {
        vec![]
    }
    pub fn load(_name: String, _dir: &std::path::Path, _appex: bool, _inspectable: bool, done: impl FnOnce(Result<(), String>) + 'static) {
        done(Err("browser extensions work on macOS 15.4 or later".into()))
    }
    pub fn unload(_name: &str) -> Result<(), String> {
        Ok(())
    }
    pub fn options_url(_name: &str) -> Option<String> {
        None
    }
    pub fn new_tab_url(_name: &str) -> Option<String> {
        None
    }
    pub fn of(_url: &str) -> Option<String> {
        None
    }
    pub fn connect(_send: impl Fn(super::Ask) + 'static) {}
    pub fn opened(_reply: u64, _tab: u64) {}
    pub fn sync(_seen: &[super::Seen], _active: Option<u64>) {}
    pub fn log_errors() {}
    pub fn permission_answer(_reply: u64, _allowed: bool) {}
    pub fn forget_saved_backgrounds() {}
    pub fn use_logins_of(_profile: Option<[u8; 16]>) {}
    pub fn any_popup_open() -> bool {
        false
    }
}

#[cfg(not(target_os = "macos"))]
pub use other::*;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn limits_name_what_valerie_cant_do() {
        let m: Value = serde_json::from_str(r#"{"permissions":["tabs","storage","offscreen","sidePanel","contextMenus","https://*/*"],
            "commands":{"autofill":{}},"optional_permissions":["privacy"]}"#).unwrap();
        assert_eq!(limits(&m, false), ["Chrome-only features (offscreen, sidePanel)"]);
        assert!(limits(&m, true).is_empty(), "store extensions get offscreen and sidePanel from the shim");
        let auth: Value = serde_json::from_str(r#"{"permissions":["idle","webRequestAuthProvider","privacy","sidePanel"],"side_panel":{"default_path":"p.html"}}"#).unwrap();
        assert_eq!(limits(&auth, true), ["Chrome-only features (privacy)"]);
        assert_eq!(limits(&auth, false), ["Chrome-only features (idle, webRequestAuthProvider, privacy, sidePanel)", "a side panel"]);
        let ok: Value = serde_json::from_str(r#"{"permissions":["tabs","scripting","storage","webRequest"],"host_permissions":["<all_urls>"]}"#).unwrap();
        assert!(limits(&ok, false).is_empty());
        let page = |k: &str| serde_json::json!({ "chrome_url_overrides": { k: "p.html" } });
        assert!(limits(&page("newtab"), true).is_empty(), "new_tab_url can show it");
        assert_eq!(limits(&page("history"), true), ["replacing the history or bookmarks page"]);
    }

    #[test]
    fn new_tabs_can_be_an_extensions() {
        assert_eq!(for_new_tabs("extension"), Some(""));
        assert_eq!(for_new_tabs(" extension: daily-dev "), Some("daily-dev"));
        for no in ["", "https://example.com", "extensions.example.com", "extension://abc/x.html"] {
            assert_eq!(for_new_tabs(no), None, "{no}");
        }
    }

    #[test]
    #[cfg(unix)]
    fn safari_extensions_in_apps_are_found_and_linked() {
        let root = std::env::temp_dir().join(format!("valerie-ext-apps-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let make = |app: &str, point: &str| {
            let ex = root.join(format!("Apps/{app}.app/Contents/PlugIns/{app} Extension.appex/Contents"));
            std::fs::create_dir_all(ex.join("Resources")).unwrap();
            std::fs::write(ex.join("Resources/manifest.json"), r#"{"name":"X","version":"1","permissions":["storage","offscreen"]}"#).unwrap();
            let mut ext = plist::Dictionary::new();
            ext.insert("NSExtensionPointIdentifier".into(), point.into());
            let mut info = plist::Dictionary::new();
            info.insert("NSExtension".into(), ext.into());
            plist::Value::Dictionary(info).to_file_xml(ex.join("Info.plist")).unwrap();
        };
        make("Pass Keeper", "com.apple.Safari.web-extension");
        make("Share Thing", "com.apple.share-services");
        let found = apps_in(&[root.join("Apps")]);
        assert_eq!(found.iter().map(|a| a.app.as_str()).collect::<Vec<_>>(), ["Pass Keeper"]);
        let dir = root.join("extensions");
        assert_eq!(add_from_app(&found[0], &dir).unwrap(), "pass-keeper");
        assert_eq!(add_from_app(&found[0], &dir).unwrap(), "pass-keeper");
        let listed = find(&dir);
        assert!(listed[0].appex && listed[0].limits == ["Chrome-only features (offscreen)"]);
        std::fs::create_dir_all(dir.join("other")).unwrap();
        let clash = InApp { app: "Other".into(), appex: found[0].appex.clone() };
        assert!(add_from_app(&clash, &dir).is_err());
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn set_on_edits_the_list_and_keeps_the_rest_of_the_file() {
        let _guard = crate::config::TEST_DIRS.lock().unwrap_or_else(|e| e.into_inner());
        let dir = std::env::temp_dir().join(format!("valerie-ext-switch-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        std::env::set_var("VALERIE_CONFIG_DIR", &dir);
        let file = dir.join("config.yaml");
        std::fs::write(&file, "# mine\nextensions:\n  enabled: true\n").unwrap();
        let read = || -> crate::config::ExtensionsConfig { crate::config::Config::load().unwrap().extensions };

        set_on(&read(), "a", false).unwrap();
        set_on(&read(), "b", false).unwrap();
        set_on(&read(), "b", false).unwrap();
        assert_eq!(read().turned_off, ["a", "b"]);
        set_on(&read(), "a", true).unwrap();
        assert_eq!(read().turned_off, ["b"]);
        assert!(std::fs::read_to_string(&file).unwrap().starts_with("# mine\n"));

        std::env::remove_var("VALERIE_CONFIG_DIR");
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
