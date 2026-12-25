//! An agent's action that waits for your yes: asked in its chat, or on Valerie's window for other programs, and on your phone
//! while you're away (mcp.ask_on_phone). "Always on this site" puts the site on your list (mcp.always_allow_sites).
//! A child of app.rs (declared there) so it can use the App.

use super::{now, App, UserEvent};
use crate::phone_asks::{Answer, Ask};
use crate::platform;
use serde_json::{json, Value};
use std::sync::mpsc::Sender;

type Reply = Sender<Result<Value, String>>;

/// One question about one action.
pub(super) struct Approval {
    /// The chat that shows it; "" for a program outside Valerie, which is asked about on the window.
    pub chat: String,
    pub tool: String,
    pub what: String,
    pub args: Value,
    /// The site that "always" would cover; None when it isn't offered.
    pub site: Option<String>,
    who: String,
    why: String,
    /// The order they came in.
    number: u64,
    reply: Reply,
}

/// Your answer.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Say {
    Yes,
    /// Yes, and don't ask again on this site.
    Site,
    No,
}

/// The buttons on the window and the phone, first to last.
fn choices(site: Option<&str>) -> Vec<(String, Say)> {
    let mut c = vec![("Allow".to_string(), Say::Yes)];
    c.extend(site.map(|s| (format!("Always allow on {s}"), Say::Site)));
    c.push(("Don't allow".into(), Say::No));
    c
}

/// What the phone's answer means. None ("I Can't") leaves the question open on the computer.
fn said_on_phone(site: Option<&str>, a: &Answer) -> Option<Say> {
    let chosen = a.choice.as_deref().filter(|_| a.done)?;
    choices(site).into_iter().find(|(words, _)| words == chosen).map(|c| c.1)
}

/// A site as you'd type it ("https://www.Example.com/x", "example.com") as the list keeps it.
fn site_named(text: &str) -> Option<String> {
    let text = text.trim();
    let whole = if text.contains("://") { text.to_string() } else { format!("https://{text}") };
    crate::mcp::site_host(&whole).filter(|h| h == "localhost" || h.contains(['.', ':']))
}

impl App {
    /// Ask about an action. `by`: the program outside Valerie, if it's one.
    pub(super) fn ask_approval(&mut self, args: &Value, what: String, shown: Value, chat: Option<(String, String)>, by: Option<&crate::programs::By>, reply: Reply) {
        let tool = args["tool"].as_str().unwrap_or("act").to_string();
        let why = match args["args"]["why"].as_str().filter(|_| tool == crate::mcp::ASK_EACH_TIME) {
            Some(w) => w.to_string(),
            None if tool == crate::mcp::ASK_EACH_TIME => "Valerie asks about this every time.".into(),
            None => "Its chat is set to ask first.".into(),
        };
        let site = args["site"].as_str().filter(|_| self.config.mcp.offer_always_allow).map(str::to_string);
        let (chat, title) = chat.unwrap_or_default();
        let who = if !title.is_empty() { title } else { by.filter(|b| !b.own && !b.name.is_empty()).map_or_else(|| "An agent".into(), |b| b.name.clone()) };
        let id = crate::mcp::random_hex()[..10].to_string();
        self.approvals_asked += 1;
        let in_sight = self.window_focused && (chat.is_empty() || self.chat_shown(&chat));
        if !in_sight {
            let open = (!chat.is_empty()).then(|| json!({ "cmd": "activate_chat", "chat": chat }));
            self.notify_valerie(&format!("✦ {who} needs you"), &format!("Let the agent {what}?"), open);
        }
        let in_chat = !chat.is_empty();
        self.chat_asks.insert(id, Approval { chat, tool, what, args: shown, site, who, why, number: self.approvals_asked, reply });
        if in_chat {
            self.render();
            self.render_chat();
        } else {
            self.show_approval();
        }
        self.ask_approvals_on_phone();
    }

    /// The next question about a program outside Valerie, on the window. One at a time, so that a phone's answer can close it.
    fn show_approval(&mut self) {
        if self.approval_shown.as_ref().is_some_and(|id| self.chat_asks.contains_key(id)) {
            return;
        }
        let Some((id, a)) = self.chat_asks.iter().filter(|(_, a)| a.chat.is_empty()).min_by_key(|(_, a)| a.number) else {
            self.approval_shown = None;
            return;
        };
        let (id, choices) = (id.clone(), choices(a.site.as_deref()));
        let (title, body) = (format!("Let the agent {}?", a.what), format!("{} wants to do this. {}", a.who, a.why));
        self.approval_shown = Some(id.clone());
        if self.main_hidden {
            self.show_main();
        }
        let buttons: Vec<&str> = choices.iter().map(|c| c.0.as_str()).collect();
        let (p, says, key) = (self.proxy.clone(), choices.iter().map(|c| c.1).collect::<Vec<_>>(), id.clone());
        platform::choose_as(&key, &self.chrome, &title, &body, &buttons, move |i| {
            super::send(&p, UserEvent::ApprovalAnswered(id, i.and_then(|i| says.get(i).copied()).unwrap_or(Say::No)));
        });
    }

    /// Your answer, from wherever you gave it first.
    pub(super) fn answer_approval(&mut self, id: &str, say: Say) {
        let Some(a) = self.chat_asks.remove(id) else { return };
        if say == Say::Site {
            if let Some(site) = &a.site {
                self.always_allow(site, true);
            }
        }
        crate::log::event("mcp", format!("{} ({}): {}", a.tool, a.who, match say { Say::Yes => "allowed", Say::Site => "allowed, and from now on for this site", Say::No => "refused" }));
        let _ = a.reply.send(Ok(json!({ "allowed": say != Say::No })));
        // Others that wait on a site you've just put on the list.
        if say == Say::Site {
            let covered: Vec<String> = self.chat_asks.iter().filter(|(_, o)| o.site.as_deref().is_some_and(|s| crate::mcp::site_listed(s, &self.config.mcp.always_allow_sites))).map(|(id, _)| id.clone()).collect();
            for id in covered {
                if let Some(o) = self.chat_asks.remove(&id) {
                    let _ = o.reply.send(Ok(json!({ "allowed": true })));
                }
            }
        }
        self.approvals_changed();
    }

    /// Questions were answered or went away: the window, the chat and the phone follow.
    pub(super) fn approvals_changed(&mut self) {
        if let Some(id) = self.approval_shown.take_if(|id| !self.chat_asks.contains_key(id)) {
            platform::close_question(&id);
        }
        self.show_approval();
        self.ask_approvals_on_phone();
        self.render();
        self.render_chat();
    }

    /// The same questions on your phone, by the same rule as other requests (mcp.ask_on_phone).
    pub(super) fn ask_approvals_on_phone(&mut self) {
        let gone: Vec<String> = self.approval_phone_asks.keys().filter(|id| !self.chat_asks.contains_key(*id)).cloned().collect();
        for phone in gone.iter().filter_map(|id| self.approval_phone_asks.remove(id)) {
            if let Some(p) = &self.phone_post {
                p.withdraw(phone);
            }
        }
        // A bug report's whole text has to be read first, which the phone's card has no room for.
        let waiting: Vec<(String, Ask)> = self.chat_asks.iter()
            .filter(|(id, a)| !self.approval_phone_asks.contains_key(*id) && !(a.tool == crate::mcp::ASK_EACH_TIME && a.args["content"].is_string()))
            .map(|(id, a)| (id.clone(), Ask {
                from: self.config.device_name(),
                who: a.who.clone(),
                note: format!("Let the agent {}?", a.what),
                choices: choices(a.site.as_deref()).into_iter().map(|c| c.0).collect(),
                ..Ask::new(now())
            }))
            .collect();
        if waiting.is_empty() || !self.asks_on_phone_now() {
            return;
        }
        for (id, ask) in waiting {
            self.approval_phone_asks.insert(id, ask.id.clone());
            self.phone_way().ask(ask);
        }
    }

    /// Your answer about an action from the phone; false when it was about something else.
    pub(super) fn approval_answered_on_phone(&mut self, answer: &Answer) -> bool {
        let Some(id) = self.approval_phone_asks.iter().find(|(_, p)| **p == answer.id).map(|(id, _)| id.clone()) else { return false };
        let say = self.chat_asks.get(&id).and_then(|a| said_on_phone(a.site.as_deref(), answer));
        // It stays in approval_phone_asks when the question stays open, so the phone isn't asked again.
        if let Some(say) = say {
            self.approval_phone_asks.remove(&id);
            self.answer_approval(&id, say);
        }
        true
    }

    /// Put a site on the list of those where agents needn't ask, or take it off.
    pub(super) fn always_allow(&mut self, site: &str, on: bool) {
        let mut list = self.config.mcp.always_allow_sites.clone();
        list.retain(|s| s != site);
        if on {
            list.push(site.to_string());
        }
        let saved = serde_json::to_string(&list).map_err(anyhow::Error::from).and_then(|l| crate::config::set_setting(&["mcp", "always_allow_sites"], &l));
        match saved {
            Ok(()) => self.reload_config(),
            Err(e) => self.toast(&format!("Couldn't save the list of sites: {e}")),
        }
        self.pages_changed(super::agents_ui::PAGE);
    }

    /// The same for the Agents page, where you type the site.
    pub(super) fn always_allow_typed(&mut self, text: &str) -> Result<(), String> {
        let site = site_named(text).ok_or_else(|| format!("{:?} isn't a site, such as example.com", text.trim()))?;
        self.always_allow(&site, true);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_phone_can_say_yes_no_or_always() {
        let a = |done, c: &str| Answer { done, choice: Some(c.into()), ..Default::default() };
        let site = Some("example.com");
        assert_eq!(said_on_phone(site, &a(true, "Allow")), Some(Say::Yes));
        assert_eq!(said_on_phone(site, &a(true, "Always allow on example.com")), Some(Say::Site));
        assert_eq!(said_on_phone(site, &a(true, "Don't allow")), Some(Say::No));
        // Never more than was offered, and "I Can't" isn't an answer.
        assert_eq!(said_on_phone(None, &a(true, "Always allow on example.com")), None);
        assert_eq!(said_on_phone(site, &a(true, "Always allow on other.com")), None);
        assert_eq!(said_on_phone(site, &a(false, "Allow")), None);
        assert_eq!(said_on_phone(site, &Answer { done: true, ..Default::default() }), None);
    }

    #[test]
    fn sites_are_kept_as_plain_names() {
        for t in ["example.com", " https://www.Example.com/cart?x=1", "http://example.com:8080"] {
            assert_eq!(site_named(t).as_deref(), Some("example.com"), "{t}");
        }
        assert_eq!(site_named("localhost:3000").as_deref(), Some("localhost"));
        for t in ["", "com", "two words", "file:///etc/hosts", "valerie://page/agents"] {
            assert_eq!(site_named(t), None, "{t}");
        }
    }
}
