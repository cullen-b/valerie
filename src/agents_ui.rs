//! The app's side of programs.rs: the question about a new program, the sign that one is at work, Stop, whose logins its
//! own tabs use, and the Agents page (valerie://page/agents). A child of app.rs (declared there) so it can use the App.

use super::{now, send, App, Target, UserEvent};
use crate::command::{Command, TabId};
use crate::programs::{self, Access, By, Place};
use serde_json::{json, Value};
use std::sync::Arc;

/// The page where you decide about programs; page tools refuse it (`page_refused`).
pub(super) const PAGE: &str = "agents";

/// The name of one of Valerie's pages: however its address is written, it opens the same page.
pub(super) fn page_name(url: &str) -> Option<String> {
    let u = url::Url::parse(url.trim()).ok().filter(|u| u.scheme() == "valerie" && u.host_str() == Some("page"))?;
    u.path_segments()?.find(|s| !s.is_empty()).map(str::to_ascii_lowercase)
}

/// What you can answer on your phone, and what each answer means.
const PHONE_CHOICES: [(&str, Access); 3] = [("Allow", Access::Allow), ("Only reading", Access::ReadOnly), ("Don't allow", Access::Refuse)];

/// Why a program's tool may not touch a page. The Agents page is yours alone; a program on another machine gets websites,
/// not files, Valerie's own pages or servers on this computer.
pub(super) fn page_refused(url: &str, by: Option<&By>) -> Option<String> {
    if page_name(url).as_deref() == Some(PAGE) {
        return Some("this page is where the user decides what agents may do, so agents can't use it".into());
    }
    if by.is_some_and(|b| b.elsewhere) && url != "about:blank" && !url.is_empty() {
        return crate::remote::out_of_reach(url);
    }
    None
}

impl App {
    /// The programs at work and the questions waiting, for the sidebar.
    pub(super) fn agents_vm(&self) -> Value {
        let working = if self.config.sidebar.agents_at_work { programs::at_work() } else { Vec::new() };
        let asks: Vec<Value> = programs::asks().iter().map(|a| json!({ "name": a.name, "elsewhere": !a.machine.is_empty() })).collect();
        json!({ "working": working, "asks": asks })
    }

    /// Whether a program at work used this tab last (sidebar.agent_tab_mark).
    pub(super) fn agent_on(&self, tab: TabId) -> Option<&str> {
        self.config.sidebar.agent_tab_mark.then(|| self.used_by.iter().find(|(_, t)| **t == tab).map(|(n, _)| n.as_str())).flatten()
    }

    /// Programs started or finished: the sidebar, the tab marks and an open Agents page follow.
    pub(super) fn agents_changed(&mut self) {
        let working = programs::at_work();
        self.used_by.retain(|n, _| working.contains(n));
        self.show_work_on_phone(false);
        self.render();
        self.pages_changed(PAGE);
    }

    /// A program wants to use Valerie for the first time. The question is in the sidebar; when that's out of sight a
    /// notification says so. Nothing here takes the keyboard or brings a window forward.
    pub(super) fn program_asks(&mut self) {
        self.render();
        self.pages_changed(PAGE);
        let in_sight = self.window_focused && !self.main_hidden && self.config.layout.sidebar_visible;
        if let Some(a) = programs::asks().last().filter(|_| !in_sight) {
            self.notify_valerie(&format!("{} wants to use Valerie", a.name), "Click to allow it or not", Some(json!({ "cmd": "show_agents" })));
        }
        self.ask_programs_on_phone();
    }

    /// The same question on your phone, by the same rule as other requests (mcp.ask_on_phone).
    pub(super) fn ask_programs_on_phone(&mut self) {
        let asks = programs::asks();
        let gone: Vec<String> = self.program_phone_asks.iter().filter(|(n, _)| !asks.iter().any(|a| a.name == **n)).map(|(n, _)| n.clone()).collect();
        for id in gone.iter().filter_map(|n| self.program_phone_asks.remove(n)) {
            if let Some(p) = &self.phone_post {
                p.withdraw(id);
            }
        }
        let waiting: Vec<_> = asks.into_iter().filter(|a| !self.program_phone_asks.contains_key(&a.name)).collect();
        if waiting.is_empty() || !self.asks_on_phone_now() {
            return;
        }
        for a in waiting {
            let ask = crate::phone_asks::Ask {
                from: self.config.device_name(),
                who: a.name.clone(),
                note: "It wants to use Valerie on this computer, with your logins.".into(),
                choices: PHONE_CHOICES.iter().map(|c| c.0.to_string()).collect(),
                ..crate::phone_asks::Ask::new(now())
            };
            self.program_phone_asks.insert(a.name, ask.id.clone());
            self.phone_way().ask(ask);
        }
    }

    /// The way to your phone, made with the first thing that goes there.
    pub(super) fn phone_way(&mut self) -> &crate::phone_asks::Post {
        use crate::phone_asks::{Heard, Post};
        let p = self.proxy.clone();
        self.phone_post.get_or_insert_with(|| Post::new(move |h| send(&p, match h {
            Heard::Answer(a) => UserEvent::AskAnswered(Box::new(a)),
            Heard::Watch(w) => UserEvent::PhoneWatches(w),
        })))
    }

    /// Tells your phone which tabs agents work on (mobile.agents_at_work): when that changes, and now and then while it stays.
    /// `now`: without the usual pause, because you've just answered there.
    pub(super) fn show_work_on_phone(&mut self, now_please: bool) {
        use crate::phone_asks::{Work, WorkTab, WORK_AGAIN, WORK_LASTS, WORK_PAUSE};
        // Without a phone in the sync repo there's nobody to show it to.
        let on = self.config.mobile.agents_at_work && self.config.sync.encrypt && self.remote.iter().any(|d| d.mobile.is_some());
        let mut tabs: Vec<WorkTab> = Vec::new();
        if on {
            for (who, t) in &self.used_by {
                // One that waits for you isn't at work, and has its own request there.
                let Some(tab) = self.state.tabs.get(t).filter(|x| x.url.starts_with("http") && !self.helping.contains_key(t)) else { continue };
                tabs.push(WorkTab { tab: *t, who: who.clone(), title: tab.display_title().to_string(), url: tab.url.clone() });
            }
            tabs.sort_by(|a, b| (&a.who, a.tab).cmp(&(&b.who, b.tab)));
        }
        let (at, id) = (now(), crate::config::device_id());
        if tabs.is_empty() {
            if self.phone_work.take().is_some() {
                self.phone_way().work(&id, None);
                self.phone_way().picture(&id, None);
            }
            return;
        }
        if let Some(w) = &self.phone_work {
            let since = at.saturating_sub(w.at);
            if since < if w.tabs == tabs { WORK_AGAIN } else if now_please { 0 } else { WORK_PAUSE } {
                return;
            }
        }
        let w = Work { id: id.clone(), from: self.config.device_name(), at, until: at + WORK_LASTS, tabs };
        self.phone_way().work(&id, Some(&w));
        self.phone_work = Some(w);
    }

    /// Your phone has a tab open that an agent works on: send what it looks like. Only a tab that it was told of.
    pub(super) fn phone_watches(&mut self, w: crate::phone_asks::Watch) {
        let id = crate::config::device_id();
        let known = self.phone_work.as_ref().is_some_and(|x| x.tabs.iter().any(|t| t.tab == w.tab)) && self.used_by.values().any(|t| *t == w.tab);
        if !known || w.id != id || w.until < now() {
            return;
        }
        let (Some(v), Some(tab)) = (self.views.get(&w.tab), self.state.tabs.get(&w.tab)) else { return };
        let (title, url, proxy) = (tab.display_title().to_string(), tab.url.clone(), self.proxy.clone());
        crate::platform::snapshot(v, 760.0, move |png| {
            if let Some(jpeg) = png.ok().and_then(|p| crate::platform::jpeg(&p)) {
                send(&proxy, UserEvent::PhonePicture(Box::new(crate::phone_asks::Picture { id, tab: w.tab, at: now(), title, url, jpeg: crate::mcp::base64(&jpeg) })));
            }
        });
    }

    /// Your answer about a program from the phone; false when it was about something else.
    pub(super) fn program_answered_on_phone(&mut self, a: &crate::phone_asks::Answer) -> bool {
        let Some(name) = self.program_phone_asks.iter().find(|(_, id)| **id == a.id).map(|(n, _)| n.clone()) else { return false };
        self.program_phone_asks.remove(&name);
        let chosen = a.choice.as_deref().and_then(|c| PHONE_CHOICES.iter().find(|p| p.0 == c)).filter(|_| a.done).map(|p| p.1);
        // "I can't" on the phone leaves the question here.
        if let (Some(access), true) = (chosen, programs::asks().iter().any(|x| x.name == name)) {
            self.answer_program(&name, access);
        }
        true
    }

    fn answer_program(&mut self, name: &str, access: Access) {
        programs::set_access(name, access);
        if access == Access::Refuse {
            self.close_tabs_of(Some(name));
        }
        self.agents_changed();
    }

    /// Close the hidden tabs of one program, or of all outside programs.
    fn close_tabs_of(&mut self, name: Option<&str>) {
        let theirs: Vec<TabId> = self.agent_tabs.iter().filter(|(_, a)| !a.by.is_empty() && name.is_none_or(|n| n == a.by)).map(|(t, _)| *t).collect();
        for t in theirs {
            self.close_web_tab(t);
        }
    }

    pub(super) fn agents_command(&mut self, cmd: Command) {
        match cmd {
            Command::AnswerProgram { name, access } => match Access::from_word(&access) {
                Some(a) => self.answer_program(&name, a),
                None => self.toast(&format!("{access:?} isn't an answer: use allow, read_only or refuse")),
            },
            Command::StopProgram { name } => {
                self.close_bar();
                programs::stop(Some(&name));
                self.close_tabs_of(Some(&name));
                self.toast(&format!("Stopped {name}. It stays out until you allow it again on the Agents page"));
                self.agents_changed();
            }
            Command::StopAllAgents => {
                self.close_bar();
                programs::stop(None);
                self.close_tabs_of(None);
                for name in self.agents_running.clone() {
                    crate::agents::stop(&name);
                }
                for chat in &self.chat_running {
                    crate::ai::stop(chat);
                }
                self.toast("Stopped every agent. AI apps stay out until you run Let Agents Carry On");
                self.agents_changed();
            }
            Command::LetAgentsCarryOn { name } => {
                self.close_bar();
                programs::allow_again(name.as_deref());
                self.agents_changed();
            }
            Command::ShowAgents => {
                self.close_bar();
                self.show_main();
                if let Err(e) = self.open_page(PAGE, true) {
                    self.toast(&e);
                }
            }
            _ => {}
        }
    }

    /// Stop buttons and the like in the command bar.
    pub(super) fn agents_palette(&self, items: &mut Vec<Value>) {
        for name in programs::at_work() {
            items.push(json!({ "kind": "agent", "title": format!("Stop {name}"), "sub": "Using Valerie now", "rank": 0, "cmd": { "cmd": "stop_program", "name": name } }));
        }
        for (name, _) in programs::list().into_iter().filter(|(_, e)| e.stopped) {
            items.push(json!({ "kind": "agent", "title": format!("Let {name} Carry On"), "sub": "You stopped it", "cmd": { "cmd": "let_agents_carry_on", "name": name } }));
        }
    }

    /// The profile for a new tab that a program opens for itself: None is the usual one for `space` (or the active one).
    pub(super) fn place_for(&self, by: Option<&By>, args: &Value) -> Result<(Option<usize>, Option<String>), String> {
        let chosen = by.map(|b| b.space.as_str()).unwrap_or("");
        Ok(match programs::place(chosen, args["space"].as_str(), |n| self.state.space_index(n))? {
            Place::Here => (None, None),
            Place::Space(i) => (Some(i), Some(self.profile_for(i))),
            Place::Clean => (None, Some(programs::CLEAN_PROFILE.into())),
        })
    }

    /// A page that a program works in runs as one in front does, also behind other tabs and on a busy computer.
    pub(super) fn agent_works_in(&self, tab: TabId) {
        #[cfg(target_os = "macos")]
        if let Some(v) = self.views.get(&tab) {
            let muted = self.state.tabs.get(&tab).is_some_and(|t| t.muted);
            crate::platform::agent_at_work(v, !muted && !self.config.tabs.autoplay_in_background && self.never_looked_at(tab));
            crate::chromium_view::agent_at_work(v);
        }
        #[cfg(not(target_os = "macos"))]
        let _ = tab;
    }

    /// A page whose process ended answers nothing until it has loaded again. One that waits for you to show it loads now.
    pub(super) fn page_runs(&mut self, op: &str, tab: Option<TabId>) -> Result<(), String> {
        if !["eval", "real_click", "screenshot", "page_pdf"].contains(&op) {
            return Ok(());
        }
        let Some(t) = self.target_tab(tab).filter(|t| self.views.contains_key(t)) else { return Ok(()) };
        match self.ended.get(&t) {
            None => Ok(()),
            Some(None) => Err(crate::mcp::PAGE_GAVE_UP.into()),
            Some(Some(_)) if self.crashed.remove(&t) => {
                self.ended.insert(t, Some(std::time::Instant::now()));
                self.load_again(t);
                Err(crate::mcp::PAGE_COMES_BACK.into())
            }
            Some(Some(at)) if at.elapsed().as_secs() < 5 => Err(crate::mcp::PAGE_COMES_BACK.into()),
            // It was only the process of a page that it was going to, and the one before is still there.
            Some(Some(_)) => {
                self.ended.remove(&t);
                Ok(())
            }
        }
    }

    /// Nobody has seen this tab's page: its players wait until somebody does.
    pub(super) fn never_looked_at(&self, tab: TabId) -> bool {
        self.background_opened.contains(&tab) || self.agent_tabs.contains_key(&tab)
    }

    /// The tab a program's call works on: checked, shown in the sidebar, and its site noted for the log.
    pub(super) fn agent_uses(&mut self, op: &str, tab: Option<TabId>, by: Option<&Arc<By>>) -> Result<(), String> {
        const ON_PAGE: &[&str] = &["eval", "real_click", "screenshot", "page_pdf", "record_steps", "record_video", "navigate", "ensure_loaded"];
        if !ON_PAGE.contains(&op) {
            return Ok(());
        }
        let Some(t) = self.target_tab(tab) else { return Ok(()) };
        let url = match crate::platform::popup(t).filter(|_| self.site_popups.contains_key(&t)) {
            Some(p) => p.url().unwrap_or_default(),
            None => self.state.tabs.get(&t).map(|x| x.url.clone()).unwrap_or_default(),
        };
        // Also before going somewhere else: until the new page answers, scripts still run in this one.
        if let Some(why) = page_refused(&url, by.map(|b| b.as_ref())) {
            return Err(why);
        }
        if op == "navigate" && !self.panes().contains(&t) {
            self.background_opened.insert(t);
        }
        self.agent_works_in(t);
        let Some(b) = by.filter(|b| !b.own) else { return Ok(()) };
        if let Some(host) = url::Url::parse(&url).ok().and_then(|u| u.host_str().map(str::to_string)).filter(|_| url.starts_with("http")) {
            *b.site.lock().unwrap_or_else(|e| e.into_inner()) = host;
        }
        if self.used_by.get(&b.name) != Some(&t) {
            self.used_by.insert(b.name.clone(), t);
            self.show_work_on_phone(false);
            if self.config.sidebar.agent_tab_mark {
                self.render();
            }
        }
        Ok(())
    }

    /// What the Agents page shows, but for the list of calls (read from the log on its own thread).
    fn agents_info(&self) -> Value {
        let working = programs::at_work();
        let list: Vec<Value> = programs::list().into_iter().map(|(name, e)| json!({
            "name": name, "access": e.access.map(Access::word), "stopped": e.stopped, "space": e.space, "machine": e.machine,
            "first": e.first, "last": e.last, "why": e.why, "working": working.contains(&name),
        })).collect();
        json!({
            "programs": list,
            "asks": programs::asks().iter().map(|a| json!({ "name": a.name, "machine": a.machine, "tool": a.tool })).collect::<Vec<_>>(),
            "paused": programs::paused(), "unasked": programs::existing_unasked(),
            "new_programs": self.config.mcp.new_programs, "agent_space": self.config.mcp.agent_space,
            "spaces": self.state.spaces.iter().map(|s| s.name.clone()).collect::<Vec<_>>(),
            "machines": crate::remote::list(),
            "sites": self.config.mcp.always_allow_sites,
        })
    }

    /// The Agents page's own requests: only Valerie's page gets here (`page_message`).
    pub(super) fn agents_page_op(&mut self, target: Target, id: String, tool: &str, args: &Value) {
        let name = args["name"].as_str().unwrap_or("").to_string();
        if tool == "agents_activity" {
            let p = self.proxy.clone();
            std::thread::spawn(move || send(&p, UserEvent::PluginReply { target, id, result: Ok(json!(programs::activity(300))) }));
            return;
        }
        let done = match args["do"].as_str().unwrap_or("") {
            _ if tool == "agents_info" => Ok(()),
            "access" => match Access::from_word(args["access"].as_str().unwrap_or("")) {
                Some(a) => {
                    self.answer_program(&name, a);
                    Ok(())
                }
                None => Err("no such answer".to_string()),
            },
            "space" => {
                let space = args["space"].as_str().unwrap_or("");
                if space.is_empty() || space == programs::CLEAN || self.state.space_index(space).is_some() {
                    programs::set_space(&name, space);
                    Ok(())
                } else {
                    Err(format!("there's no space called {space:?}"))
                }
            }
            "forget" => {
                programs::forget(&name);
                Ok(())
            }
            "stop" => {
                self.agents_command(Command::StopProgram { name });
                Ok(())
            }
            "carry_on" => {
                programs::allow_again(Some(&name).filter(|n| !n.is_empty()).map(String::as_str));
                Ok(())
            }
            "ask_from_now_on" => {
                programs::ask_from_now_on();
                Ok(())
            }
            "allow_site" => self.always_allow_typed(args["site"].as_str().unwrap_or("")),
            "ask_on_site" => {
                self.always_allow(args["site"].as_str().unwrap_or(""), false);
                Ok(())
            }
            "remove_machine" => crate::remote::remove(&name).map(|_| ()),
            other => Err(format!("unknown: {other}")),
        };
        if done.is_ok() && tool != "agents_info" {
            self.agents_changed();
        }
        let info = done.map(|()| self.agents_info());
        self.plugin_reply(target, &id, info);
    }

    /// `valerie programs …` and `valerie remote …`. A program can run these too, so they only ever take away: letting one
    /// in is a click in Valerie.
    pub(super) fn programs_cli(&mut self, args: &Value) -> Result<Value, String> {
        let name = args["with"]["name"].as_str().unwrap_or("");
        let known = || -> Result<(), String> {
            programs::list().iter().any(|(n, _)| n == name).then_some(()).ok_or_else(|| format!("no program called {name:?} has used Valerie (see `valerie programs`)"))
        };
        match args["do"].as_str().unwrap_or("") {
            "programs" => Ok(self.agents_info()),
            "stop" if name.is_empty() => {
                self.agents_command(Command::StopAllAgents);
                Ok(json!("stopped"))
            }
            "stop" => known().map(|()| {
                self.agents_command(Command::StopProgram { name: name.into() });
                json!("stopped")
            }),
            "refuse" => known().map(|()| {
                self.answer_program(name, Access::Refuse);
                json!("refused")
            }),
            "remotes_changed" => {
                crate::remote::keep_up(self.config.mcp.port);
                self.pages_changed(PAGE);
                Ok(json!("ok"))
            }
            other => Err(format!("this Valerie doesn't know {other}")),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn agents_cant_use_the_page_that_decides_about_them() {
        for url in ["valerie://page/agents", "valerie://page/agents?x=1", "valerie://page/agents#top", "valerie://page/agents/", "valerie://page//agents", "VALERIE://page/Agents/x"] {
            assert!(page_refused(url, None).is_some(), "{url}");
        }
        assert!(page_refused("valerie://page/downloads", None).is_none());
        let there = By { name: "Codex on box".into(), elsewhere: true, ..By::default() };
        for url in ["valerie://page/downloads", "file:///etc/hosts", "http://localhost:3000/", "http://127.0.0.1:7777/", "http://[::1]/", "chat:abc"] {
            assert!(page_refused(url, Some(&there)).is_some(), "{url}");
        }
        assert!(page_refused("https://example.com/", Some(&there)).is_none());
    }

    #[test]
    fn every_answer_on_the_phone_means_something() {
        assert_eq!(PHONE_CHOICES.map(|c| c.1), [Access::Allow, Access::ReadOnly, Access::Refuse]);
    }
}
