//! The app's side of Chromium for chosen sites: which engine a tab gets, the commands that switch it, and the download.
//! A child of app.rs (declared there) so it can use the App. chromium.rs installs it; chromium_view.rs shows its pages.

use super::{logins_ui, passkeys_ui, platform, routing, send, site_of, App, Source, Target, UserEvent};
use crate::chromium;
use crate::command::{Command, TabId};
use crate::config;
use serde_json::{json, Value};
use std::cell::RefCell;
use std::collections::HashMap;

#[derive(Default)]
pub(super) struct State {
    /// The tabs whose page Chromium shows, each with cookies to bring along until its page is made.
    tabs: HashMap<TabId, RefCell<Vec<Value>>>,
    /// The profile of the little window's or Peek's page that Chromium shows next ("" = a private window's).
    next: RefCell<Option<String>>,
    /// WebKit's cookies for a tab that's about to change engines.
    logins: HashMap<TabId, Vec<Value>>,
    /// The tab that opens in Chromium once it's downloaded.
    wanted_by: Option<TabId>,
    /// Every site opens in it then.
    wanted_everywhere: bool,
    downloading: bool,
    /// How much of a download that somebody asked for is here.
    percent: u64,
    looked_for_update: bool,
}

pub enum Event {
    /// The cookies that WebKit keeps for a tab's site.
    Logins(TabId, Vec<Value>),
    /// The cookies of a profile that another browser's sign-ins were brought into (moving_ui.rs).
    Imported(TabId, Vec<Value>),
    /// Make a page again, in a new view.
    Rebuild(Target),
    /// "View Page Source" in a page's right-click menu.
    Source(Target),
    Download,
    /// How much has arrived, 0 to 100.
    Progress(u64),
    /// `asked`: somebody is waiting for it (a newer version comes by itself).
    Downloaded { result: Result<String, String>, asked: bool },
    Remove,
}

/// What a page in Chromium says to Valerie. `url`: the address of the frame that says it, from Chromium itself.
/// `frame`: that frame's page, name and origin.
pub fn from_page(target: Target, main: bool, url: String, frame: (u64, &str, &str), msg: String) -> Option<UserEvent> {
    #[cfg(target_os = "macos")]
    if let Some(ev) = (!main).then(|| logins_ui::from_chromium_frame(target, frame, &url, &msg)).flatten() {
        return Some(ev);
    }
    #[cfg(not(target_os = "macos"))]
    let _ = frame;
    if msg.starts_with(passkeys_ui::MESSAGE) {
        return main.then_some(UserEvent::PasskeyAsked { target, from: url, msg });
    }
    (main || !logins_ui::only_for_the_page(&msg)).then_some(UserEvent::Ipc { from: Source::Page(target), msg })
}

impl App {
    /// Whether an address opens in Chromium: chosen, installed and working.
    pub(super) fn wants_chromium(&self, url: &str) -> bool {
        #[cfg(target_os = "macos")]
        return (url.starts_with("chrome-extension://") && crate::chromium_extensions::any() || chromium::wants(&self.config.pages.engine, self.site_settings(url).engine.as_deref(), url)) && chromium::installed().is_some() && crate::chromium_view::usable();
        #[cfg(not(target_os = "macos"))]
        {
            let _ = url;
            false
        }
    }

    pub(super) fn in_chromium(&self, tab: TabId) -> bool {
        self.chromium.tabs.contains_key(&tab)
    }

    /// Whether a tab's page went to a site that opens in the other engine. A sign-in stays where it started, because it
    /// reports back to the page that asked for it.
    pub(super) fn wrong_engine(&self, tab: TabId, url: &str) -> bool {
        url.starts_with("http") && !routing::needs_its_opener(url) && self.views.contains_key(&tab) && self.wants_chromium(url) != self.in_chromium(tab)
    }

    /// Settles which engine shows the tab's next page. True for Chromium, which starts now if it hasn't yet.
    pub(super) fn choose_engine(&mut self, tab: TabId, url: &str) -> bool {
        let cookies = self.chromium.logins.remove(&tab).unwrap_or_default();
        self.chromium.tabs.remove(&tab);
        #[cfg(target_os = "macos")]
        if self.wants_chromium(url) && crate::chromium_view::start(self.view_profiles.get(&tab).map(String::as_str).unwrap_or_default()) {
            self.chromium.tabs.insert(tab, RefCell::new(cookies));
            return true;
        }
        let _ = (cookies, url);
        false
    }

    /// The same for the page that's made next in a little window or Peek.
    pub(super) fn choose_window_engine(&self, url: &str, profile: &str) {
        #[cfg(target_os = "macos")]
        let chromium = self.wants_chromium(url) && crate::chromium_view::start(&if profile.is_empty() { self.profile_for(self.state.active_space) } else { profile.to_string() });
        #[cfg(not(target_os = "macos"))]
        let chromium = false;
        let _ = url;
        self.chromium.next.replace(chromium.then(|| profile.to_string()));
    }

    /// For the page being made, if Chromium shows it: its profile, and the cookies to bring along, once.
    pub(super) fn chromium_next(&self, target: Target) -> Option<(String, Vec<Value>)> {
        match target {
            Target::Tab(id) => self.chromium.tabs.get(&id).map(|c| (self.view_profiles.get(&id).cloned().unwrap_or_default(), c.take())),
            Target::Little(..) | Target::Peek => self.chromium.next.take().map(|profile| (profile, vec![])),
            Target::Panel(_) | Target::Popup(_) => None,
        }
    }

    /// Whether a little window's or Peek's page would open `url` in the engine it isn't in (`wrong_engine` for tabs).
    pub(super) fn other_engine(&self, view: &wry::WebView, url: &str) -> bool {
        #[cfg(target_os = "macos")]
        return url.starts_with("http") && !routing::needs_its_opener(url) && self.wants_chromium(url) != crate::chromium_view::shows(view);
        #[cfg(not(target_os = "macos"))]
        {
            let _ = (view, url);
            false
        }
    }

    /// A little window's live page became a tab's. Whether it's in Chromium.
    pub(super) fn moved_to_tab(&mut self, tab: TabId, view: &wry::WebView) -> bool {
        #[cfg(target_os = "macos")]
        if crate::chromium_view::shows(view) {
            self.chromium.tabs.insert(tab, RefCell::default());
            return true;
        }
        let _ = (tab, view);
        false
    }

    /// The user agent a page is made with. Chromium says what it is unless you chose one yourself.
    pub(super) fn page_agent(&self, url: &str, in_chromium: bool) -> String {
        if !in_chromium {
            return self.agent_for_url(url);
        }
        match self.site_settings(url).user_agent.as_deref().map(str::trim) {
            Some("chrome") => chromium::chrome_agent().unwrap_or_default(),
            Some("safari") => platform::safari_user_agent(),
            Some(a) if !a.is_empty() => a.to_string(),
            _ => self.config.user_agent.clone(),
        }
    }

    pub(super) fn chromium_command(&mut self, cmd: Command) {
        self.close_bar();
        match cmd {
            Command::OpenSiteInChromium => self.open_site_in("chromium"),
            Command::OpenSiteInWebkit => self.open_site_in("webkit"),
            Command::OpenEverySiteInChromium => self.open_every_site_in("chromium"),
            Command::OpenEverySiteInWebkit => self.open_every_site_in("webkit"),
            Command::DownloadChromium => match chromium::installed() {
                Some((version, _)) if chromium::update_waiting().is_none() => self.toast(&format!("Chromium {version} is installed. \"Open This Site in Chromium\" uses it")),
                _ => self.offer_chromium(),
            },
            Command::RemoveChromium => {
                if chromium::installed().is_none() {
                    return self.toast("Chromium isn't installed");
                }
                let p = self.proxy.clone();
                platform::ask(&self.chrome, "Remove Chromium?", "Your sites open in WebKit again. What they kept in Chromium, such as logins, is deleted.", "Remove", "Keep", move |yes| {
                    if yes {
                        send(&p, UserEvent::Chromium(Event::Remove));
                    }
                });
            }
            _ => {}
        }
    }

    /// Opens the current site in an engine from now on, starting with this tab.
    fn open_site_in(&mut self, engine: &str) {
        let Some(tab) = self.state.active_tab() else { return };
        let url = self.state.tabs.get(&tab).map(|t| t.url.clone()).unwrap_or_default();
        let Some(site) = site_of(&url).filter(|_| url.starts_with("http")) else { return self.toast("This page always opens in WebKit") };
        let chromium = engine == "chromium";
        if chromium && chromium::installed().is_none() {
            (self.chromium.wanted_by, self.chromium.wanted_everywhere) = (Some(tab), false);
            return self.offer_chromium();
        }
        if let Err(e) = config::set_setting(&["sites", &site, "engine"], engine) {
            return self.toast(&format!("Couldn't save that: {e}"));
        }
        self.reload_config();
        if self.site_settings(&url).engine.as_deref() != Some(engine) {
            return self.toast(&format!("Another sites: entry in your config decides this for {site}"));
        }
        if self.wants_chromium(&url) != chromium {
            return self.toast("Chromium couldn't start (the log says why). Restart Valerie to try again");
        }
        if self.in_chromium(tab) == chromium && self.views.contains_key(&tab) {
            return self.toast(&format!("{site} already opens in {}", name(chromium)));
        }
        #[cfg(target_os = "macos")]
        if let Some(v) = self.views.get(&tab).filter(|_| chromium && self.config.pages.bring_logins_to_chromium) {
            let p = self.proxy.clone();
            return crate::chromium_view::webkit_cookies(v, &url, move |cookies| send(&p, UserEvent::Chromium(Event::Logins(tab, cookies))));
        }
        self.change_engine(tab);
    }

    /// Every site opens in an engine from now on, open tabs included.
    fn open_every_site_in(&mut self, engine: &str) {
        let chromium = engine == "chromium";
        if chromium && chromium::installed().is_none() {
            self.chromium.wanted_everywhere = true;
            return self.offer_chromium();
        }
        if self.config.pages.engine == engine {
            return self.toast(&format!("Every site opens in {} already", name(chromium)));
        }
        if let Err(e) = config::set_setting(&["pages", "engine"], engine) {
            return self.toast(&format!("Couldn't save that: {e}"));
        }
        self.reload_config();
        if self.config.pages.engine != engine {
            return self.toast("Another file in your config decides this");
        }
        if chromium && !self.wants_chromium("https://example.com/") {
            return self.toast("Chromium couldn't start (the log says why). Restart Valerie to try again");
        }
        let url_of = |app: &Self, id: TabId| app.state.tabs.get(&id).map(|t| t.url.clone()).unwrap_or_default();
        let (active, panes) = (self.state.active_tab(), self.panes());
        // What you typed, a call or music there stays: such a page changes when it next loads.
        let (kept, change): (Vec<TabId>, Vec<TabId>) = self.views.keys().copied().filter(|id| self.wrong_engine(*id, &url_of(self, *id))).partition(|id| self.unfinished(id));
        for id in change {
            let url = url_of(self, id);
            if panes.contains(&id) || active == Some(id) {
                self.rebuild_page(id);
            } else {
                self.drop_view_for(id, &url);
                self.unload(id);
            }
        }
        self.render();
        let logins = match (chromium, self.config.pages.bring_logins_to_chromium) {
            (true, true) => ", with your logins",
            (true, false) => ". It keeps its own logins, so you may need to sign in",
            _ => "",
        };
        let kept = match kept.len() {
            0 => String::new(),
            1 => ". A tab in use changes when you reload it".into(),
            n => format!(". {n} tabs in use change when you reload them"),
        };
        self.toast(&format!("Every site opens in {} from now on{logins}{kept}", name(chromium)));
    }

    /// What a tab takes along when its next page, `url`, opens in Chromium and this one is in WebKit. Chromium can't read
    /// WebKit's history, but it can go to the same addresses.
    pub(super) fn history_for_chromium(&self, tab: TabId, url: &str) -> Option<Vec<u8>> {
        #[cfg(target_os = "macos")]
        if self.config.tabs.keep_back_history && !self.in_chromium(tab) && self.wants_chromium(url) {
            return self.views.get(&tab).map(|v| crate::chromium_view::history_from(v, url));
        }
        let _ = (tab, url);
        None
    }

    /// Lets go of a tab's page, whose next one shows `url`.
    pub(super) fn drop_view_for(&mut self, tab: TabId, url: &str) {
        let along = self.history_for_chromium(tab, url);
        self.drop_view(tab);
        if let Some(h) = along {
            crate::page_history::keep(tab, url, &h);
        }
    }

    /// Builds the tab's page again, in the engine its address now has.
    fn rebuild_page(&mut self, tab: TabId) {
        let url = self.state.tabs.get(&tab).map(|t| t.url.clone()).unwrap_or_default();
        self.drop_view_for(tab, &url);
        self.ready_views.remove(&tab);
        self.committed_url.remove(&tab);
        self.ensure_view(tab);
        self.layout();
        if self.state.active_tab() == Some(tab) {
            self.focus_active();
        }
        self.render();
    }

    fn change_engine(&mut self, tab: TabId) {
        let Some(url) = self.state.tabs.get(&tab).map(|t| t.url.clone()) else { return };
        self.rebuild_page(tab);
        let (site, chromium) = (site_of(&url).unwrap_or_default(), self.in_chromium(tab));
        let login = if chromium && self.config.pages.bring_logins_to_chromium { "" } else { ". It keeps its own logins, so you may need to sign in" };
        self.toast(&format!("{site} opens in {} from now on{login}", name(chromium)));
    }

    /// The two engines for the welcome guide; null where there's only one.
    fn engine_for_guide(&self) -> Value {
        let here = chromium::installed().is_some();
        let release = chromium::release();
        if !chromium::supported() || !here && release.is_none() {
            return Value::Null;
        }
        json!({ "on": self.config.pages.engine, "here": here, "megabytes": release.map(|r| r.megabytes()),
            "coming": (self.chromium.downloading && self.chromium.wanted_everywhere).then_some(self.chromium.percent) })
    }

    pub(super) fn engine_from_guide(&mut self, engine: &str) {
        match engine {
            // Takes back a choice whose download is still on its way.
            "webkit" if self.config.pages.engine == "webkit" => self.chromium.wanted_everywhere = false,
            "chromium" if self.chromium.downloading && chromium::installed().is_none() => self.chromium.wanted_everywhere = true,
            "chromium" | "webkit" => self.open_every_site_in(engine),
            _ => return,
        }
        self.tell_guide_the_engine();
    }

    pub(super) fn tell_guide_the_engine(&self) {
        self.welcome_send(&json!({ "type": "engine", "engine": self.engine_for_guide() }));
    }

    /// Asks before it downloads anything.
    fn offer_chromium(&mut self) {
        if !chromium::supported() {
            return self.toast("Chromium needs a Mac with Apple silicon");
        }
        if self.chromium.downloading {
            return self.toast("Chromium is still downloading");
        }
        let Some(release) = chromium::release() else { return self.toast("This version of Valerie has no Chromium to download yet") };
        let body = format!(
            "Valerie shows pages with WebKit, the engine that's part of macOS. Chromium is the engine in Chrome, and some sites work better in it. {}\n\nIt's a {} MB download and takes about 300 MB on disk. It can't play films with copy protection (Netflix, Disney+), and it doesn't run the Safari extensions that come with apps, only ones from the Chrome Web Store.",
            if self.chromium.wanted_everywhere || self.config.pages.engine == "chromium" { "Every site will use it, with the logins you have now." } else { "Only the sites you choose use it." },
            release.megabytes()
        );
        let p = self.proxy.clone();
        platform::ask(&self.chrome, "Download Chromium?", &body, "Download", "Not Now", move |yes| {
            if yes {
                send(&p, UserEvent::Chromium(Event::Download));
            }
        });
    }

    /// Offers the download once when a setting asks for Chromium and it isn't there (a new config, or one synced from
    /// another computer).
    pub(super) fn offer_chromium_for_settings(&mut self) {
        let chosen = self.config.pages.engine == "chromium" || self.config.sites.values().flatten().any(|s| s.engine.as_deref() == Some("chromium"));
        if chosen && !self.main_hidden && chromium::supported() && chromium::installed().is_none() && chromium::release().is_some() && !chromium::offered_before() {
            self.offer_chromium();
        }
    }

    /// Once a run: a newer Chromium means security fixes, so it's fetched without asking and used from the next start.
    pub(super) fn update_chromium(&mut self) {
        if !self.chromium.looked_for_update && self.config.updates.check {
            self.chromium.looked_for_update = true;
            if chromium::update_waiting().is_some() {
                self.download_chromium(false);
            }
        }
    }

    fn download_chromium(&mut self, asked: bool) {
        let Some(release) = chromium::release().filter(|_| !self.chromium.downloading) else { return };
        self.chromium.downloading = true;
        crate::log::line("chromium", format!("downloading {} ({} MB)", release.version, release.megabytes()));
        let p = self.proxy.clone();
        std::thread::spawn(move || {
            let told = std::cell::Cell::new(0);
            let result = chromium::install(&release, |percent| {
                if asked && percent / 25 > told.get() {
                    told.set(percent / 25);
                    send(&p, UserEvent::Chromium(Event::Progress(told.get() * 25)));
                }
            });
            send(&p, UserEvent::Chromium(Event::Downloaded { result: result.map(|_| release.version).map_err(|e| format!("{e:#}")), asked }));
        });
    }

    /// Chromium was removed: what little windows and Peek show opens in WebKit.
    fn windows_leave_chromium(&mut self) {
        let mut pages = vec![];
        for (id, l) in &self.littles {
            pages.extend(l.order.iter().filter(|n| l.view_of(**n).is_some_and(|v| self.other_engine(v, if **n == l.page { &l.url } else { l.others.iter().find(|p| p.n == **n).map_or("", |p| &p.url) }))).map(|n| (*id, *n)));
        }
        for (id, n) in pages {
            if let Some(url) = self.littles.get_mut(&id).and_then(|l| l.page_mut(n)).map(|(url, _)| url.clone()) {
                self.little_change_engine(id, n, &url);
            }
        }
        self.parked_peeks.clear();
        if let Some(url) = self.peek.as_ref().filter(|p| self.other_engine(&p.view, &p.url)).map(|p| p.url.clone()) {
            self.open_peek(&url);
        }
    }

    pub(super) fn chromium_event(&mut self, ev: Event) {
        match ev {
            Event::Logins(tab, cookies) => {
                self.chromium.logins.insert(tab, cookies);
                self.change_engine(tab);
            }
            Event::Imported(tab, cookies) => {
                if self.state.tabs.contains_key(&tab) && !self.views.contains_key(&tab) {
                    self.chromium.logins.insert(tab, cookies);
                    self.rebuild_page(tab);
                }
            }
            Event::Rebuild(target) => match self.adopted_target(target) {
                Target::Tab(tab) => self.rebuild_page(tab),
                Target::Little(id, n) => {
                    if let Some(url) = self.littles.get_mut(&id).and_then(|l| l.page_mut(n)).map(|(url, _)| url.clone()) {
                        self.little_change_engine(id, n, &url);
                    }
                }
                Target::Peek => {
                    if let Some(url) = self.peek.as_ref().map(|p| p.url.clone()) {
                        self.open_peek(&url);
                    }
                }
                Target::Panel(_) | Target::Popup(_) => {}
            },
            Event::Source(target) => {
                if let Target::Tab(tab) = self.adopted_target(target) {
                    if let (Some(v), Some(t)) = (self.views.get(&tab), self.state.tabs.get(&tab)) {
                        self.page_file(&Command::ViewSource, v, t.display_title(), &t.url);
                    }
                }
            }
            Event::Download => {
                self.chromium.percent = 0;
                self.download_chromium(true);
                self.toast("Downloading Chromium…");
                self.tell_guide_the_engine();
            }
            Event::Progress(percent) => {
                self.chromium.percent = percent;
                self.toast(&format!("Downloading Chromium: {percent}%"));
                self.tell_guide_the_engine();
            }
            Event::Downloaded { result, asked } => {
                self.chromium.downloading = false;
                let (waiting, everywhere) = (self.chromium.wanted_by.take(), std::mem::take(&mut self.chromium.wanted_everywhere));
                match result {
                    Err(e) => {
                        crate::log::line("chromium", format!("couldn't install: {e}"));
                        if asked {
                            self.toast(&format!("Couldn't install Chromium: {e}"));
                        }
                    }
                    Ok(version) => {
                        crate::log::line("chromium", format!("installed {version}"));
                        if asked {
                            self.toast("Chromium is installed. \"Open This Site in Chromium\" uses it");
                        }
                        if asked && everywhere {
                            self.open_every_site_in("chromium");
                        } else if asked && waiting.is_some() && waiting == self.state.active_tab() {
                            self.open_site_in("chromium");
                        }
                    }
                }
                self.tell_guide_the_engine();
            }
            Event::Remove => {
                if let Err(e) = chromium::remove() {
                    crate::log::line("chromium", format!("couldn't remove it: {e}"));
                    return self.toast(&format!("Couldn't remove Chromium: {e}"));
                }
                crate::log::line("chromium", "removed");
                let open: Vec<TabId> = self.chromium.tabs.keys().copied().collect();
                let panes = self.panes();
                for tab in open {
                    self.unload(tab);
                    self.chromium.tabs.remove(&tab);
                    if panes.contains(&tab) {
                        self.ensure_view(tab);
                    }
                }
                self.windows_leave_chromium();
                self.layout();
                self.focus_active();
                self.render();
                self.toast("Chromium is removed. Your sites open in WebKit");
            }
        }
    }
}

fn name(chromium: bool) -> &'static str {
    if chromium { "Chromium" } else { "WebKit" }
}
