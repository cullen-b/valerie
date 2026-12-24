//! The app's side of phone_passkeys.rs: which page may ask, the panel with the code, and the way back to the page.
//! A child of app.rs (declared there) so it can use the App.

use super::{cookie_base, send, App, Target, UserEvent};
use crate::phone_passkeys::{self as phone, Ask, Failure, Said};
use crate::platform;
use serde_json::{json, Value};

/// How a page's request starts (ui/phone-passkeys.js). It goes around the usual messages because WebKit's word for which
/// page sent it has to come along.
pub(super) const MESSAGE: &str = r#"{"t":"phone_passkey","#;

/// The request on the screen. One at a time.
pub(super) struct Asked {
    number: u64,
    target: Target,
    /// The page's own number for it.
    id: String,
    origin: String,
    title: String,
    /// Signing in with Safari could help: it's a sign-in, in a tab.
    safari: bool,
    /// None once it failed: then the panel only says why.
    run: Option<phone::Run>,
    panel: platform::PasskeyPanel,
}

/// "https://a.com:8443/x" → "https://a.com:8443"; None for addresses that aren't a website's.
fn origin(url: &str) -> Option<url::Url> {
    let u = url::Url::parse(url).ok().filter(|u| matches!(u.scheme(), "https" | "http"))?;
    url::Url::parse(&u.origin().ascii_serialization()).ok()
}

impl App {
    /// Whether sites' passkeys come from your phone (`passwords.phone_passkeys`). With Apple's permission WebKit does it all.
    pub(super) fn phone_passkeys(&self) -> bool {
        cfg!(target_os = "macos") && self.config.passwords.phone_passkeys && self.config.passwords.offer_passkeys != "off" && !self.offer_passkeys()
    }

    /// A page wants a passkey, or no longer does. `from`: the address of the frame that asked, from WebKit or Chromium.
    pub(super) fn passkey_asked(&mut self, target: Target, from: &str, m: &Value) {
        let Some(id) = m["id"].as_str().filter(|i| !i.is_empty() && i.len() < 64) else { return };
        if m["kind"] == "stop" {
            if self.passkey.as_ref().is_some_and(|a| a.target == target && a.id == id) {
                self.passkey = None;
            }
            return;
        }
        // The page shown has to be the one that asked, not a frame of another site in it.
        let Some(at) = origin(from).filter(|o| self.origin_of_target(target).and_then(|u| origin(&u)).as_ref() == Some(o)) else {
            return crate::log::line("passkeys", format!("asked by {}, which isn't the page shown: nothing was done", origin(from).map_or("a page without an address".into(), |o| o.origin().ascii_serialization())));
        };
        let (at_text, host) = (at.origin().ascii_serialization(), at.host_str().unwrap_or_default().to_string());
        let refuse = |app: &App, why: &str, name: &str, words: &str| {
            crate::log::line("passkeys", format!("{host} asked for a passkey: {why}"));
            app.passkey_answer(target, &at_text, id, None, name, words);
        };
        let off = "Passkeys aren't available in this browser.";
        if !self.phone_passkeys() {
            return refuse(self, "passwords.phone_passkeys is off", "NotSupportedError", off);
        }
        let create = m["kind"] == "create";
        let rp = if create { m["options"]["rp"]["id"].as_str() } else { m["options"]["rpId"].as_str() }.unwrap_or_default().to_ascii_lowercase();
        if !phone::may_use(&at, &rp, cookie_base) {
            return refuse(self, "for a name that isn't its own", "SecurityError", "The relying party ID is not a registrable domain suffix of, nor equal to the current domain.");
        }
        let seen = match target {
            Target::Tab(t) => self.panes().contains(&t),
            _ => true,
        };
        if !seen {
            return refuse(self, "its tab isn't on screen", "NotAllowedError", "The page isn't visible.");
        }
        if self.passkey.as_ref().is_some_and(|a| a.target != target && a.run.is_some()) {
            return refuse(self, "another page is asking already", "NotAllowedError", "Another request is open.");
        }
        // By itself a page gets to ask once; after that only when you click.
        if m["clicked"].as_bool() != Some(true) && !self.passkey_offered.insert(host.clone()) {
            return refuse(self, "by itself, again", "NotAllowedError", "The operation needs a click.");
        }
        self.passkey = None;
        self.passkeys_asked += 1;
        let number = self.passkeys_asked;
        let ask = Ask { create, origin: at_text.clone(), options: m["options"].clone() };
        let p = self.proxy.clone();
        let run = match phone::start(&ask, move |said| send(&p, UserEvent::PasskeySaid(number, said))) {
            Ok(r) => r,
            Err(e) => return refuse(self, &format!("the helper didn't start: {e}"), "NotAllowedError", off),
        };
        let title = if create { format!("Save a passkey for {host}") } else { format!("Use a passkey for {host}") };
        let body = if create { "It's saved on your phone, with your other passkeys." } else { "It stays on your phone, which only tells the site that it's you." };
        let button = self.config.passwords.passkey_safari_button.as_str();
        let safari = !create && button != "never" && self.safari_passkeys() && matches!(target, Target::Tab(_));
        let Some(panel) = self.passkey_panel(number, target, &title, body, safari && button == "always") else { return };
        crate::log::line("passkeys", format!("{host} asked {} a passkey: asking the phone", if create { "to save" } else { "for" }));
        self.passkey = Some(Asked { number, target, id: id.to_string(), origin: at_text, title, safari, run: Some(run), panel });
    }

    fn passkey_panel(&self, number: u64, target: Target, title: &str, body: &str, safari: bool) -> Option<platform::PasskeyPanel> {
        let buttons: &[&str] = if safari { &["Cancel", "Use Safari Instead"] } else { &["Cancel"] };
        let p = self.proxy.clone();
        let done = move |button| send(&p, UserEvent::PasskeyClosed(number, button));
        match target {
            Target::Popup(w) => match platform::popup(w)? {
                #[cfg(target_os = "macos")]
                platform::PopupPage::Chromium(id) => match crate::chromium_view::popup_view(id) {
                    Some(v) => Some(platform::passkey_panel(&v, title, body, buttons, done)),
                    None => self.view_for(self.opener(target)).map(|v| platform::passkey_panel(v, title, body, buttons, done)),
                },
                page => page.web().map(|v| platform::passkey_panel(&v, title, body, buttons, done)),
            },
            _ => self.view_for(target).map(|v| platform::passkey_panel(v, title, body, buttons, done)),
        }
    }

    pub(super) fn passkey_said(&mut self, number: u64, said: Said) {
        let Some(a) = self.passkey.as_mut().filter(|a| a.number == number) else { return };
        match said {
            Said::Bluetooth => a.panel.show(None, "Allow Bluetooth: it tells Valerie that your phone is next to this Mac."),
            Said::Code(text) => match phone::picture(&text) {
                Some(p) => a.panel.show(Some(&p), "Scan this with your phone's camera"),
                None => crate::log::line("passkeys", "couldn't draw the code"),
            },
            Said::Near => a.panel.show(None, "Found your phone. Connecting…"),
            Said::Confirm => a.panel.show(None, "Confirm on your phone"),
            Said::Done(answer) => {
                let Some(a) = self.passkey.take() else { return };
                crate::log::line("passkeys", format!("{}: the phone answered", a.origin));
                self.passkey_answer(a.target, &a.origin, &a.id, Some(&answer), "", "");
            }
            Said::Failed(what, why) => {
                crate::log::line("passkeys", format!("{}: no passkey from the phone: {what:?}, {why}", a.origin));
                a.run = None;
                let help = match what {
                    Failure::BluetoothDenied => "Valerie may not use Bluetooth. Turn it on in System Settings > Privacy & Security > Bluetooth, then try again.",
                    Failure::BluetoothOff => "Bluetooth is off. Turn it on, then try again.",
                    Failure::NoPhone => "No phone scanned the code. Try again when you have it at hand.",
                    Failure::Exists => "Your phone already has a passkey for this account.",
                    Failure::Declined => "",
                    Failure::Other => "That didn't work. Try again.",
                };
                a.panel.show(None, help);
                let (target, origin, id) = (a.target, a.origin.clone(), a.id.clone());
                // The phone can't help now, so Safari is worth offering: a new panel, as one can't get another button.
                if a.safari && !help.is_empty() && self.config.passwords.passkey_safari_button != "always" {
                    let title = a.title.clone();
                    if let Some(panel) = self.passkey_panel(number, target, &title, "", true) {
                        panel.show(None, help);
                        if let Some(a) = self.passkey.as_mut() {
                            a.panel = panel;
                        }
                    }
                }
                // You ended it on the phone, so there's nothing left to read here.
                if help.is_empty() {
                    self.passkey = None;
                }
                let name = if what == Failure::Exists { "InvalidStateError" } else { "NotAllowedError" };
                self.passkey_answer(target, &origin, &id, None, name, "The operation either timed out or was not allowed.");
            }
        }
    }

    /// Cancel (0), or Safari instead (1).
    pub(super) fn passkey_closed(&mut self, number: u64, button: usize) {
        if self.passkey.as_ref().is_none_or(|a| a.number != number) {
            return;
        }
        let Some(a) = self.passkey.take() else { return };
        if a.run.is_some() {
            self.passkey_answer(a.target, &a.origin, &a.id, None, "NotAllowedError", "The operation either timed out or was not allowed.");
        }
        if let (1, Target::Tab(t)) = (button, a.target) {
            self.sign_in_with_safari(t);
        }
    }

    /// The panel goes when its page does.
    pub(super) fn check_passkey(&mut self) {
        let gone = self.passkey.as_ref().is_some_and(|a| self.origin_of_target(a.target).and_then(|u| origin(&u)).is_none_or(|o| o.origin().ascii_serialization() != a.origin));
        if gone {
            self.passkey = None;
        }
    }

    /// Only to a page of the same site: it may have moved on meanwhile.
    fn passkey_answer(&self, target: Target, origin: &str, id: &str, answer: Option<&Value>, name: &str, words: &str) {
        let js = format!("location.origin === {} && window.__valeriePasskey && __valeriePasskey({}, {}, {}, {})", json!(origin), json!(id), json!(answer), json!(name), json!(words));
        match target {
            Target::Popup(w) => {
                if let Some(p) = platform::popup(w) {
                    p.eval(&js, |_| ());
                }
            }
            _ => {
                if let Some(v) = self.view_for(target) {
                    let _ = v.evaluate_script(&js);
                }
            }
        }
    }
}
