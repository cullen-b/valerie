//! Pages whose script never ends. Such a page can't be asked anything any more, so leaving or reloading it waits for the
//! script, and so do the site's other tabs that share its process. A child of app.rs, so it can read the App's views.
//! When the user (or an agent) leaves or reloads a page that doesn't answer, its process is ended and the tab goes on.

use super::{send, App, UserEvent};
use crate::command::TabId;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};
use tao::event_loop::EventLoopProxy;

/// How long a page that's being left or reloaded may stay silent, alone in its process or with other tabs.
const PATIENCE: [Duration; 2] = [Duration::from_secs(3), Duration::from_secs(6)];
/// The same with developer tools open, where the page may stand still at a breakpoint, and for the tabs that a closed one leaves
/// behind in its process.
const LONG_PATIENCE: Duration = Duration::from_secs(15);

static PROXY: OnceLock<Mutex<EventLoopProxy<UserEvent>>> = OnceLock::new();
static COUNT: AtomicU64 = AtomicU64::new(0);

/// A page that was asked for a sign of life.
pub struct Asked {
    number: u64,
    /// How often it was asked: one that's just changing pages gives no answer, but the next one does.
    times: u8,
    /// Where the tab goes afterwards; none: it loads the same address again.
    then: Option<String>,
}

pub fn start(proxy: &EventLoopProxy<UserEvent>) {
    let _ = PROXY.set(Mutex::new(proxy.clone()));
}

/// The engine says that a page doesn't react to the mouse or the keyboard. `view` is its web view's address.
pub fn said(view: usize) {
    if let Some(p) = PROXY.get().and_then(|p| p.lock().ok()) {
        send(&p, UserEvent::PageStuck { view });
    }
}

#[cfg(target_os = "macos")]
fn address(v: &wry::WebView) -> usize {
    use wry::WebViewExtMacOS;
    objc2::rc::Retained::as_ptr(&v.webview()) as *const () as usize
}
#[cfg(not(target_os = "macos"))]
fn address(_v: &wry::WebView) -> usize {
    0
}

/// Asks a page for a sign of life. The answer comes as `PageAnswers`.
fn ask(v: &wry::WebView, proxy: &EventLoopProxy<UserEvent>, tab: TabId, number: u64) -> bool {
    let proxy = proxy.clone();
    v.evaluate_script_with_callback("1", move |r| send(&proxy, UserEvent::PageAnswers { tab, number, really: r.trim() == "1" })).is_ok()
}

impl App {
    /// Call just before a tab's page is told to leave or load again.
    pub(super) fn leaving(&mut self, tab: TabId, then: Option<&str>) {
        // A web view that hasn't shown a page yet doesn't answer either.
        let Some(v) = self.views.get(&tab).filter(|_| self.committed_url.contains_key(&tab)) else { return };
        let process = self.page_process(v);
        let mut others = self.views.iter().filter(|(t, o)| **t != tab && process.is_some() && self.page_process(o) == process).peekable();
        let shared = others.peek().is_some();
        let looked_into = v.is_devtools_open() || others.any(|(_, o)| o.is_devtools_open());
        self.wait_for(tab, then, if looked_into { LONG_PATIENCE } else { PATIENCE[shared as usize] });
    }

    fn wait_for(&mut self, tab: TabId, then: Option<&str>, patience: Duration) {
        let Some(v) = self.views.get(&tab) else { return };
        let number = COUNT.fetch_add(1, Ordering::Relaxed);
        if !ask(v, &self.proxy, tab, number) {
            return;
        }
        self.asked_pages.insert(tab, Asked { number, times: 1, then: then.map(str::to_string) });
        let proxy = self.proxy.clone();
        std::thread::spawn(move || {
            std::thread::sleep(patience);
            send(&proxy, UserEvent::PageSilent { tab, number });
        });
    }

    /// Call before a tab's web view goes. The script of a stuck page would run on if the site's other tabs share its process:
    /// one of them is asked, and if it's silent too, they start again.
    pub(super) fn closing(&mut self, tab: TabId) {
        let Some(process) = self.views.get(&tab).and_then(|v| self.page_process(v)) else { return };
        let others: Vec<_> = self.views.iter().filter(|(t, v)| **t != tab && self.page_process(v) == Some(process)).collect();
        if others.iter().any(|(_, v)| v.is_devtools_open()) {
            return;
        }
        let other = others.iter().map(|(t, _)| **t).find(|t| self.committed_url.contains_key(t) && !self.asked_pages.contains_key(t));
        if let Some(other) = other {
            self.wait_for(other, None, LONG_PATIENCE);
        }
    }

    pub(super) fn page_answers(&mut self, tab: TabId, number: u64, really: bool) {
        let Some(asked) = self.asked_pages.get_mut(&tab).filter(|a| a.number == number) else { return };
        if really {
            self.asked_pages.remove(&tab);
        } else if asked.times < 5 {
            asked.times += 1;
            if let Some(v) = self.views.get(&tab) {
                ask(v, &self.proxy, tab, number);
            }
        }
    }

    pub(super) fn page_silent(&mut self, tab: TabId, number: u64) {
        if self.asked_pages.get(&tab).is_none_or(|a| a.number != number) {
            return;
        }
        let Some(asked) = self.asked_pages.remove(&tab) else { return };
        // A page with a question open waits for the user.
        if crate::platform::question_open() {
            return self.wait_for(tab, asked.then.as_deref(), LONG_PATIENCE);
        }
        let Some(view) = self.views.get(&tab) else { return };
        let ended = self.page_process(view).map(super::task_manager::end_web_process);
        crate::log::line("page", format!("tab {tab} didn't answer and was being left: {}", match &ended {
            Some(Ok(())) => "ended its process".into(),
            Some(Err(e)) => format!("built it again ({e})"),
            None => "built it again".to_string(),
        }));
        if ended == Some(Ok(())) {
            // The rest follows when the engine says that the process is gone (see `after_stuck`).
            self.left_stuck.insert(tab, (Instant::now(), asked.then));
            self.ended_stuck = Some(Instant::now());
            return;
        }
        self.unload(tab);
        self.ensure_view(tab);
        self.layout();
        self.render();
    }

    /// Whether `tab`'s process ended because of `page_silent`; then the tab goes where it was going.
    pub(super) fn after_stuck(&mut self, tab: TabId) -> bool {
        let Some((at, then)) = self.left_stuck.remove(&tab) else {
            // Another tab that was in that process. WebKit would never finish loading it again, so it gets a new web view.
            let too = self.ended_stuck.is_some_and(|at| at.elapsed() < Duration::from_secs(5)) && self.views.contains_key(&tab);
            if too {
                self.unload(tab);
                if self.panes().contains(&tab) {
                    self.ensure_view(tab);
                    self.layout();
                }
                self.render();
            }
            return too;
        };
        if at.elapsed() > Duration::from_secs(30) {
            return false;
        }
        match then {
            Some(url) => self.load_in(tab, &url),
            None => self.load_again(tab),
        }
        true
    }

    fn load_in(&self, tab: TabId, url: &str) {
        let Some(v) = self.views.get(&tab) else { return };
        let headers = self.header_map(url);
        let _ = if headers.is_empty() { v.load_url(url) } else { v.load_url_with_headers(url, headers) };
    }

    /// Reloads a tab's page. The engine has nothing to reload when the page never came (its process ended first, or you stopped
    /// it), or when the tab was on its way to another one: then its address is loaded.
    pub(super) fn load_again(&self, tab: TabId) {
        let (Some(v), Some(t)) = (self.views.get(&tab), self.state.tabs.get(&tab)) else { return };
        if self.committed_url.get(&tab) == Some(&t.url) || !t.url.starts_with("http") {
            let _ = v.reload();
        } else {
            self.load_in(tab, &t.url);
        }
    }

    /// The engine noticed that a page on screen doesn't react: say what helps, in the sidebar, since the page can't show it.
    pub(super) fn page_stuck(&mut self, view: usize) {
        let Some(tab) = self.views.iter().find(|(_, v)| address(v) == view).map(|(t, _)| *t) else { return };
        crate::log::line("page", format!("tab {tab} doesn't react"));
        // It may just wait for an answer, or stand still at a breakpoint.
        if crate::platform::question_open() || self.views.get(&tab).is_some_and(|v| v.is_devtools_open()) {
            return;
        }
        if self.panes().contains(&tab) && self.stuck_said.get(&tab).is_none_or(|at| at.elapsed() > Duration::from_secs(60)) {
            self.stuck_said.insert(tab, Instant::now());
            self.toast_beside("This page isn't responding. Reload it to start it again");
        }
    }
}
