//! Logins beyond the page's own sign-in box: boxes in frames from other sites (ui/frame-logins.js), "Fill In" from the command
//! bar, and "Add Password…". A child of app.rs (declared there) so it can use the App.

use super::{cookie_base, send, ui, user_css, watching_password_store, App, Target, UserEvent, MAX_UNTRUSTED_IPC, PASSWORD_KINDS};
use crate::{passwords, platform};
use serde_json::{json, Value};
use std::sync::mpsc::Sender;
use tao::event_loop::EventLoopProxy;

type Reply = Sender<Result<Value, String>>;

/// How a frame's message starts (ui/frame-logins.js).
const MESSAGE: &str = r#"{"t":"frame_login","#;

/// What a page or a frame says about its sign-in boxes: its origin, a space, and login-fields.js's loginSpot().
const SPOT_JS: &str = r#"(() => { const v = window.top === window ? window.__valerie : window.__valerieLogins; return v && v.loginSpot ? location.origin + " " + v.loginSpot() : ""; })()"#;

/// A place to fill a login in: the page itself or a frame in it, and that one's origin.
#[derive(Debug, Clone, PartialEq)]
pub struct Spot {
    frame: Option<u64>,
    origin: String,
}

#[derive(Debug)]
pub enum Event {
    /// A frame's sign-in box said something; `origin` is the engine's word for whose frame it is.
    Frame { target: Target, frame: u64, origin: String, msg: String },
    /// Where on the page "Fill In" can put this login.
    Spots { target: Target, login: passwords::Entry, spot: Option<Spot> },
    /// The person agreed to give it to another site.
    FillAnyway { target: Target, login: passwords::Entry, spot: Spot },
    Read { target: Target, login: passwords::Entry, spot: Option<Spot>, read: Result<Option<String>, String> },
    /// The person's answer to an agent's add_password.
    AgentMayAdd { vault: String, origin: String, username: String, password: Option<String>, reply: Reply, ok: bool },
}

impl Event {
    pub fn retarget(self, t: impl Fn(Target) -> Target) -> Event {
        match self {
            Event::Frame { target, frame, origin, msg } => Event::Frame { target: t(target), frame, origin, msg },
            Event::Spots { target, login, spot } => Event::Spots { target: t(target), login, spot },
            Event::FillAnyway { target, login, spot } => Event::FillAnyway { target: t(target), login, spot },
            Event::Read { target, login, spot, read } => Event::Read { target: t(target), login, spot, read },
            ev => ev,
        }
    }
}

/// A login being added by hand; the command bar asks for whatever is still None, then for the password.
pub struct Adding {
    nonce: String,
    vault: String,
    origin: Option<String>,
    username: Option<String>,
    /// The agent that waits to hear whether it was saved.
    reply: Option<Reply>,
}

/// A frame's message about its sign-in box, as an event. `info`: wry's "valerie-frame", good only right now.
#[cfg(target_os = "macos")]
pub fn from_frame(target: Target, info: usize, body: &str) -> Option<UserEvent> {
    if !body.starts_with(MESSAGE) || body.len() > MAX_UNTRUSTED_IPC {
        return None;
    }
    let (frame, origin) = crate::page_frames::sender(info)?;
    Some(UserEvent::Logins(Event::Frame { target, frame, origin, msg: body.to_string() }))
}

/// The same for a frame in Chromium: its page there, its name, and its origin as its own process knew it before the site's
/// scripts ran. That has to fit the address that Chromium says it shows.
#[cfg(target_os = "macos")]
pub fn from_chromium_frame(target: Target, (page, name, origin): (u64, &str, &str), url: &str, body: &str) -> Option<UserEvent> {
    if !body.starts_with(MESSAGE) || body.len() > MAX_UNTRUSTED_IPC || name.is_empty() {
        return None;
    }
    let origin = passwords::origin_of(origin).filter(|o| passwords::origin_of(url).as_ref() == Some(o))?;
    let frame = crate::page_frames::chromium_sender(page, name);
    Some(UserEvent::Logins(Event::Frame { target, frame, origin, msg: body.to_string() }))
}

/// Messages a frame may not send, because they'd count as the page's own: an ad could offer to save a password for its page.
pub fn only_for_the_page(body: &str) -> bool {
    body.len() <= MAX_UNTRUSTED_IPC
        && serde_json::from_str::<Value>(body).is_ok_and(|m| m["t"].as_str().is_some_and(|t| t == "frame_login" || PASSWORD_KINDS.contains(&t)))
}

/// Puts a secret on the clipboard and takes it off after 45 seconds, unless something else was copied. Blocks: off the main thread.
pub fn copy_for_a_while(proxy: &EventLoopProxy<UserEvent>, text: &str, said: &str) {
    if arboard::Clipboard::new().and_then(|mut c| c.set_text(text)).is_err() {
        return send(proxy, UserEvent::Toast("Couldn't copy the password".into()));
    }
    if !said.is_empty() {
        send(proxy, UserEvent::Toast(said.into()));
    }
    std::thread::sleep(std::time::Duration::from_secs(45));
    if let Ok(mut c) = arboard::Clipboard::new() {
        if c.get_text().ok().as_deref() == Some(text) {
            let _ = c.set_text(String::new());
        }
    }
}

fn host_of(origin: &str) -> String {
    url::Url::parse(origin).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_default()
}

/// The best of what each place said: the box you were in, then a password box, then a username box; the page before its frames.
fn best_spot(said: Vec<(Option<u64>, String)>) -> Option<Spot> {
    let mut best: Option<(u8, Spot)> = None;
    for (frame, s) in said {
        let Some((origin, n)) = s.split_once(' ').and_then(|(o, n)| Some((passwords::origin_of(o)?, n.parse::<u8>().ok()?))) else { continue };
        if n > 0 && best.as_ref().is_none_or(|(b, _)| n > *b) {
            best = Some((n, Spot { frame, origin }));
        }
    }
    best.map(|(_, s)| s)
}

/// Whether a login saved for `saved` may go to `to` without asking: the same site, and never from https to http.
fn same_site(saved: &str, to: &str) -> bool {
    let (Ok(a), Ok(b)) = (url::Url::parse(saved), url::Url::parse(to)) else { return false };
    if a.origin() == b.origin() {
        return true;
    }
    let (Some(url::Host::Domain(x)), Some(url::Host::Domain(y))) = (a.host(), b.host()) else { return false };
    b.scheme() == "https" && cookie_base(x) == cookie_base(y)
}

impl App {
    pub(super) fn frame_logins_script(&self) -> String {
        let p = &self.config.passwords;
        if !(cfg!(target_os = "macos") && p.enabled && p.in_frames) {
            return String::new();
        }
        let cfg = json!({ "accent": self.theme_for(self.state.active_space).accent, "strings": self.strings, "ui_css": user_css("page.css", &self.config) });
        format!("(function (CFG) {{\n{}\n{}\n}})({cfg});", ui("login-fields.js"), ui("frame-logins.js"))
    }

    /// Calls login-fields.js in the page, or in a frame of it if that still holds the site it did.
    pub(super) fn run_logins(&self, target: Target, frame: Option<u64>, origin: &str, call: &str) {
        let Some(frame) = frame else { return self.run_in(target, &format!("window.__valerie && __valerie.{call}")) };
        self.run_in_frame(target, frame, &frame_js(origin, call), |_| {});
    }

    #[cfg(target_os = "macos")]
    fn run_in_frame(&self, target: Target, frame: u64, js: &str, done: impl FnOnce(String) + 'static) {
        if crate::page_frames::in_chromium(frame) {
            crate::page_frames::run_in_chromium(frame, js, done);
        } else if let Target::Popup(id) = target {
            if let Some(p) = platform::popup(id).and_then(platform::PopupPage::web) {
                crate::page_frames::run(&p, frame, js, done);
            }
        } else if let Some(v) = self.view_for(target) {
            crate::page_frames::run(v, frame, js, done);
        }
    }

    #[cfg(not(target_os = "macos"))]
    fn run_in_frame(&self, _: Target, _: u64, _: &str, _: impl FnOnce(String) + 'static) {}

    pub(super) fn forget_offers(&mut self, target: Target) {
        self.fill_offers.retain(|(t, _), _| *t != target);
        self.code_offers.retain(|(t, _), _| *t != target);
        self.login_frame.take_if(|(t, _)| *t == target);
    }

    pub(super) fn logins_event(&mut self, ev: Event) {
        match ev {
            Event::Frame { target, frame, origin, msg } => {
                let Ok(m) = serde_json::from_str::<Value>(&msg) else { return };
                let kind = m["kind"].as_str().unwrap_or("").to_string();
                if !(self.config.passwords.enabled && self.config.passwords.in_frames) || !["login_form", "fill", "credential", "login_name", "otp_field", "fill_code"].contains(&kind.as_str()) {
                    return;
                }
                if kind == "login_form" {
                    self.login_frame = Some((target, origin.clone()));
                }
                self.password_message(target, Some(frame), origin, &kind, &m);
            }
            Event::Spots { target, login, spot } => self.fill_at(target, login, spot),
            Event::FillAnyway { target, login, spot } => self.read_to_fill(target, login, Some(spot)),
            Event::Read { target, login, spot, read } => self.fill_read(target, login, spot, read),
            Event::AgentMayAdd { vault, origin, username, password, reply, ok } => self.agent_may_add(vault, origin, username, password, reply, ok),
        }
    }

    // ---------------------------------------------------------------- "Fill In" from the command bar

    /// The page "Fill In" is about: the little window in front, else the tab.
    fn page_in_front(&self) -> Option<Target> {
        let little = self.focused_little.and_then(|id| self.littles.get(&id).map(|l| Target::Little(id, l.page)));
        little.or_else(|| self.state.active_tab().map(Target::Tab))
    }

    /// Rows that fill a login in. `all`: other spaces' too, for the list that shows nothing else.
    pub(super) fn fill_rows(&self, all: bool) -> Vec<Value> {
        let p = &self.config.passwords;
        if !(p.enabled && p.fill_from_command_bar) {
            return vec![];
        }
        let page = self.page_in_front();
        let here = page.and_then(|t| self.origin_of_target(t)).map(|o| cookie_base(&host_of(&o)));
        let framed = self.login_frame.as_ref().filter(|(t, _)| Some(*t) == page).map(|(_, o)| cookie_base(&host_of(o)));
        let mut vaults = page.map_or_else(|| self.config.vaults_for(&self.profile_for(self.state.active_space)), |t| self.vaults_for_target(t));
        if all && p.other_spaces {
            for v in self.config.profiles.iter().map(|x| &x.name).chain(p.shared.iter().map(|x| &x.name)) {
                if !vaults.contains(v) {
                    vaults.push(v.clone());
                }
            }
        }
        let mut rows: Vec<(bool, Value)> = passwords::list(&vaults)
            .into_iter()
            .map(|e| {
                let host = host_of(&e.origin);
                let near = [&here, &framed].iter().any(|h| h.as_deref() == Some(cookie_base(&host).as_str()));
                let title = format!("{}: {host} — {}", self.translate("Fill In"), e.username);
                (near, json!({ "kind": "fill", "title": title, "sub": e.vault, "here": near as u8,
                               "cmd": { "cmd": "fill_password", "vault": e.vault, "origin": e.origin, "username": e.username } }))
            })
            .collect();
        rows.sort_by_key(|(near, _)| !near);
        rows.into_iter().map(|(_, r)| r).collect()
    }

    pub(super) fn pick_login_to_fill(&mut self) {
        if !(self.config.passwords.enabled && self.config.passwords.fill_from_command_bar) {
            return self.toast("Filling in from the command bar is turned off (passwords.fill_from_command_bar)");
        }
        let rows = self.fill_rows(true);
        if rows.is_empty() {
            return self.toast("No passwords are saved yet: \"Add Password…\" in the command bar adds one");
        }
        let title = self.translate("Which login do you want to fill in?");
        self.open_list(&title, rows);
    }

    /// Looks for a sign-in box on the page and in its frames; `Event::Spots` carries on.
    pub(super) fn fill_from_bar(&mut self, login: passwords::Entry) {
        if !(self.config.passwords.enabled && self.config.passwords.fill_from_command_bar) {
            return self.toast("Filling in from the command bar is turned off (passwords.fill_from_command_bar)");
        }
        let Some(target) = self.page_in_front() else { return self.toast("Open the page to sign in to first") };
        let proxy = self.proxy.clone();
        let Some(v) = self.view_for(target) else { return self.toast("Open the page to sign in to first") };
        #[cfg(target_os = "macos")]
        if self.config.passwords.in_frames {
            return crate::page_frames::ask_all(v, SPOT_JS, move |said| send(&proxy, UserEvent::Logins(Event::Spots { target, login, spot: best_spot(said) })));
        }
        let _ = v.evaluate_script_with_callback(SPOT_JS, move |said| {
            let said = serde_json::from_str::<String>(&said).unwrap_or_default();
            send(&proxy, UserEvent::Logins(Event::Spots { target, login: login.clone(), spot: best_spot(vec![(None, said)]) }));
        });
    }

    fn fill_at(&mut self, target: Target, login: passwords::Entry, spot: Option<Spot>) {
        let Some(spot) = spot else {
            if !self.config.passwords.fill_copies_password {
                return self.toast("There's no sign-in box on this page");
            }
            return self.read_to_fill(target, login, None);
        };
        if !self.config.passwords.ask_before_other_site || same_site(&login.origin, &spot.origin) {
            return self.read_to_fill(target, login, Some(spot));
        }
        let (saved, to) = (host_of(&login.origin), spot.origin.trim_start_matches("https://").to_string());
        let title = self.translate(&format!("Give your {saved} login to {to}?"));
        let body = self.translate(&format!("It was saved for {saved}. {to} will be able to read the username and password."));
        let proxy = self.proxy.clone();
        platform::ask(&self.chrome, &title, &body, &self.translate("Fill In"), &self.translate("Cancel"), move |ok| {
            if ok {
                send(&proxy, UserEvent::Logins(Event::FillAnyway { target, login, spot }));
            }
        });
    }

    fn read_to_fill(&mut self, target: Target, login: passwords::Entry, spot: Option<Spot>) {
        let proxy = self.proxy.clone();
        std::thread::spawn(move || {
            let read = watching_password_store(&proxy, || passwords::password(&login)).map_err(|e| e.to_string());
            send(&proxy, UserEvent::Logins(Event::Read { target, login, spot, read }));
        });
    }

    fn fill_read(&mut self, target: Target, login: passwords::Entry, spot: Option<Spot>, read: Result<Option<String>, String>) {
        let pw = match read {
            Ok(Some(pw)) => pw,
            Ok(None) => return self.toast("That password is no longer saved"),
            Err(err) => return self.toast(&format!("Couldn't use saved passwords: {err}")),
        };
        let (copies, proxy) = (self.config.passwords.fill_copies_password, self.proxy.clone());
        let secret = pw.clone();
        let tell = move |filled: String| {
            let said = match (filled.trim_matches('"'), copies) {
                ("password", true) => "Filled in. The password is copied too, for 45 seconds",
                ("password", false) => "Filled in",
                ("username", true) => "Username filled in. The password is copied, for 45 seconds",
                ("username", false) => "Username filled in. Fill in again once the page asks for the password",
                (_, true) => "No sign-in box took it, so the password is copied, for 45 seconds",
                (_, false) => "There's no sign-in box on this page any more",
            };
            crate::log::line("passwords", format!("fill in: {said}"));
            if !copies {
                return send(&proxy, UserEvent::Toast(said.into()));
            }
            std::thread::spawn(move || copy_for_a_while(&proxy, &secret, said));
        };
        let Some(spot) = spot else { return tell(String::new()) };
        let call = format!("fillHere({}, {})", json!(login.username), json!(pw));
        match spot.frame {
            Some(frame) => self.run_in_frame(target, frame, &format!("String({} || \"\")", frame_js(&spot.origin, &call)), tell),
            None => {
                let js = format!("String((location.origin === {} && window.__valerie && __valerie.{call}) || \"\")", json!(spot.origin));
                let tell = std::cell::RefCell::new(Some(tell));
                if let Some(v) = self.view_for(target) {
                    let _ = super::focus_view(v);
                    let tell = std::sync::Mutex::new(tell.take());
                    let _ = v.evaluate_script_with_callback(&js, move |s| {
                        if let Some(tell) = tell.lock().ok().and_then(|mut t| t.take()) {
                            tell(s);
                        }
                    });
                }
            }
        }
    }

    // ---------------------------------------------------------------- "Add Password…"

    pub(super) fn add_password(&mut self, site: Option<String>, username: Option<String>) {
        if !self.config.passwords.enabled {
            return self.toast("Saved passwords are turned off (passwords.enabled)");
        }
        let origin = site.as_deref().and_then(passwords::origin_typed);
        self.start_adding(origin, username, None, None);
    }

    fn start_adding(&mut self, origin: Option<String>, username: Option<String>, vault: Option<String>, reply: Option<Reply>) {
        let vault = vault.unwrap_or_else(|| self.vault_in_front());
        self.adding_password = Some(Adding { nonce: String::new(), vault, origin, username, reply });
        self.ask_next_part();
    }

    /// Where a login added by hand goes: the vault that "Save password?" offers first.
    fn vault_in_front(&self) -> String {
        let vaults = self.page_in_front().map_or_else(|| self.config.vaults_for(&self.profile_for(self.state.active_space)), |t| self.vaults_for_target(t));
        vaults.into_iter().next().unwrap_or_default()
    }

    fn ask_next_part(&mut self) {
        let page = self.page_in_front();
        // The site to suggest is the one whose sign-in box is on screen: the frame's, when it's in one.
        let site = page.and_then(|p| self.login_frame.as_ref().filter(|(t, _)| *t == p).map(|(_, o)| o.clone()).or_else(|| self.origin_of_target(p)));
        let Some(a) = &mut self.adding_password else { return };
        a.nonce = crate::mcp::random_hex();
        let (nonce, origin, username, vault) = (a.nonce.clone(), a.origin.clone(), a.username.clone(), a.vault.clone());
        let host = origin.as_deref().map(host_of).unwrap_or_default();
        let (label, value, secret, optional) = match (&origin, &username) {
            (None, _) => (self.translate("Which site is the password for? (its address)"), site.unwrap_or_default(), false, false),
            (Some(_), None) => (format!("{} {host}", self.translate("Username or email for")), String::new(), false, true),
            (Some(o), Some(u)) => {
                let known = passwords::list(std::slice::from_ref(&vault)).iter().any(|e| e.origin == *o && e.username == *u);
                let what = if known { "New password (replaces the saved one) for" } else { "Password for" };
                (format!("{} {u} · {host}", self.translate(what)), String::new(), true, false)
            }
        };
        let data = json!({ "mode": "prompt", "prompt": { "label": label, "value": value, "then": {}, "field": "", "reply": "add_password", "secret": secret, "optional": optional, "nonce": nonce },
                           "theme": self.theme_for(self.state.active_space), "items": [], "options": self.config.command_bar, "escape_hints": self.config.escape_hints, "font": self.config.layout.font });
        self.show_overlay(format!("palette.open({data})"));
    }

    /// What was typed into the command bar for the part it asked about.
    pub(super) fn adding_answer(&mut self, m: &Value) {
        let typed = m["value"].as_str().unwrap_or_default().to_string();
        let Some(a) = self.adding_password.as_mut().filter(|a| m["nonce"].as_str() == Some(a.nonce.as_str())) else { return };
        if a.origin.is_none() {
            a.origin = passwords::origin_typed(&typed);
            if a.origin.is_none() {
                let why = self.translate("That isn't a website's address. Type one like example.com");
                if let Some(ov) = &self.overlay {
                    let _ = ov.evaluate_script(&format!("palette.promptError({})", json!(why)));
                }
                return;
            }
            return self.ask_next_part();
        }
        if a.username.is_none() {
            a.username = Some(typed);
            return self.ask_next_part();
        }
        let Some(Adding { vault, origin: Some(origin), username: Some(username), reply, .. }) = self.adding_password.take() else { return };
        self.close_bar();
        self.save_by_hand(vault, origin, username, typed, reply);
    }

    /// The command bar closed before the login was complete.
    pub(super) fn stop_adding_password(&mut self) {
        if let Some(reply) = self.adding_password.take().and_then(|a| a.reply) {
            let _ = reply.send(Err("The user closed the box without entering a password. Nothing was saved; don't try again unless they ask.".into()));
        }
    }

    fn save_by_hand(&mut self, vault: String, origin: String, username: String, password: String, reply: Option<Reply>) {
        let proxy = self.proxy.clone();
        std::thread::spawn(move || {
            let saved = watching_password_store(&proxy, || passwords::save(&vault, &origin, &username, &password));
            let said = match &saved {
                Ok(()) => format!("Password for {} saved to {vault}", host_of(&origin)),
                Err(e) => format!("Could not save password: {e}"),
            };
            if let Some(reply) = reply {
                let _ = reply.send(saved.map(|()| json!({ "saved": true, "site": origin, "username": username, "vault": vault })).map_err(|e| e.to_string()));
            }
            send(&proxy, UserEvent::Toast(said));
        });
    }

    /// An agent's add_password: nothing is saved, and no box opens, before the person says yes.
    pub(super) fn agent_adds_password(&mut self, args: &Value, reply: Reply) {
        let refuse = |why: &str| drop(reply.send(Err(why.into())));
        if !self.config.passwords.enabled {
            return refuse("saved passwords are off (the passwords.enabled setting)");
        }
        let Some(origin) = args["site"].as_str().and_then(passwords::origin_typed) else { return refuse("site isn't a website's address: give one like example.com") };
        let Some(username) = args["username"].as_str().map(|u| u.trim().to_string()).filter(|u| u.len() <= 320) else { return refuse("say which username or email it's for (username)") };
        let password = args["password"].as_str().filter(|p| !p.is_empty()).map(str::to_string);
        if password.as_ref().is_some_and(|p| p.len() > 1024) {
            return refuse("that password is too long");
        }
        let vault = self.vault_in_front();
        let known = passwords::list(std::slice::from_ref(&vault)).iter().any(|e| e.origin == origin && e.username == username);
        let site = origin.trim_start_matches("https://");
        let who = if username.is_empty() { String::new() } else { format!(" for {username}") };
        let title = self.translate(&format!("Save a password{who} on {site}?"));
        let mut body = format!("An agent wants to add it to your saved passwords ({vault}).");
        if known {
            body += " It replaces the one that's saved for that login now.";
        }
        if password.is_none() {
            body += " You type the password yourself; the agent doesn't see it.";
        }
        let yes = if password.is_some() { "Save" } else { "Enter Password" };
        let proxy = self.proxy.clone();
        platform::ask(&self.chrome, &title, &self.translate(&body), &self.translate(yes), &self.translate("Don't Save"), move |ok| {
            send(&proxy, UserEvent::Logins(Event::AgentMayAdd { vault, origin, username, password, reply, ok }));
        });
    }

    fn agent_may_add(&mut self, vault: String, origin: String, username: String, password: Option<String>, reply: Reply, ok: bool) {
        if !ok {
            let _ = reply.send(Err("The user said no. Don't try again.".into()));
            return;
        }
        match password {
            Some(pw) => self.save_by_hand(vault, origin, username, pw, Some(reply)),
            None => {
                self.close_bar();
                self.start_adding(Some(origin), Some(username), Some(vault), Some(reply));
            }
        }
    }
}

/// A call into frame-logins.js that only runs while the frame still shows `origin`: it may have moved on to another site.
fn frame_js(origin: &str, call: &str) -> String {
    format!("(location.origin === {} && window.__valerieLogins && __valerieLogins.{call})", json!(origin))
}

#[cfg(test)]
mod tests {
    use super::super::{PendingSave, Target};
    use super::{best_spot, only_for_the_page, same_site, Spot};

    #[test]
    fn the_save_question_comes_back_after_a_slow_second_step() {
        let asked = || PendingSave { target: Target::Tab(1), origin: String::new(), username: String::new(), password: String::new(), nonce: String::new(), at: 1000, late: None };
        // Redirects right after the password.
        assert!(asked().again(1003));
        // The code from the phone took 40 seconds: the page after it and its redirects ask, pages opened later don't.
        let mut p = asked();
        assert!(p.again(1040) && p.again(1045));
        assert!(!p.again(1060));
        assert!(!asked().again(1121));
    }

    #[test]
    fn fill_in_picks_the_box_you_were_in_and_the_page_before_its_frames() {
        let spot = |frame, origin: &str| Some(Spot { frame, origin: origin.into() });
        let said = |list: &[(Option<u64>, &str)]| best_spot(list.iter().map(|(f, s)| (*f, s.to_string())).collect());
        assert_eq!(said(&[(None, "https://a.com 0"), (Some(7), ""), (Some(9), "https://id.b.com 2")]), spot(Some(9), "https://id.b.com"));
        assert_eq!(said(&[(None, "https://a.com 2"), (Some(9), "https://b.com 2")]), spot(None, "https://a.com"));
        assert_eq!(said(&[(None, "https://a.com 1"), (Some(9), "https://b.com 3")]), spot(Some(9), "https://b.com"));
        // A sandboxed frame has no site of its own.
        assert_eq!(said(&[(None, "https://a.com 0"), (Some(9), "null 3")]), None);
    }

    #[test]
    fn a_login_goes_to_another_site_only_when_asked() {
        assert!(same_site("https://appleid.apple.com", "https://idmsa.apple.com"));
        assert!(same_site("http://localhost:3000", "http://localhost:3000"));
        for (saved, to) in [("https://apple.com", "https://apple.com.evil.com"), ("https://apple.com", "http://apple.com"),
                            ("https://a.github.io", "https://b.github.io"), ("http://192.168.1.1", "http://10.0.1.1")] {
            assert!(!same_site(saved, to), "{saved} -> {to}");
        }
    }

    #[test]
    fn a_frame_cannot_speak_for_its_page() {
        assert!(only_for_the_page(r#"{"t":"credential","username":"a","password":"b"}"#));
        assert!(only_for_the_page(r#"{ "t": "login_form" }"#));
        assert!(!only_for_the_page(r#"{"t":"hover","url":""}"#));
    }
}
