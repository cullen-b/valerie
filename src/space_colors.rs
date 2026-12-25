//! The colors of your spaces: "Space Colors" (a step of the welcome guide, also on its own), and picks that come from your
//! phone. They're kept in config.yaml, so they sync. A child of app.rs (declared there) so it can use the App.

use super::{snapshot_config, App};
use crate::config::{Theme, ThemeRef};
use crate::phone_requests::{color_ok, write_changes, Change};
use serde_json::{json, Value};

impl App {
    /// The space's own look, whatever the window layout on screen puts over it.
    pub(super) fn space_theme(&self, i: usize) -> Theme {
        self.config.theme(Some(&self.space_theme_ref(i)))
    }

    fn space_theme_ref(&self, i: usize) -> ThemeRef {
        if let Some(n) = self.state.spaces.get(i).and_then(|s| s.theme.clone()) {
            return ThemeRef::Named(n);
        }
        self.space_cfg(i).and_then(|s| s.theme.clone()).unwrap_or_else(|| {
            let names = self.config.theme_names();
            ThemeRef::Named(names[i % names.len()].clone())
        })
    }

    /// What the guide's color step draws. The Mobile space is only there once sync can bring its color to a phone.
    pub(super) fn space_colors(&self) -> Value {
        let named = |r: &ThemeRef| match r {
            ThemeRef::Named(n) => json!(n),
            ThemeRef::Inline(_) => Value::Null,
        };
        let mut spaces: Vec<Value> = self
            .state
            .spaces
            .iter()
            .enumerate()
            .map(|(i, s)| {
                let r = self.space_theme_ref(i);
                json!({ "name": s.name, "icon": self.space_cfg(i).and_then(|c| c.icon.clone()).unwrap_or_default(), "mobile": false, "pick": named(&r), "theme": self.config.theme(Some(&r)) })
            })
            .collect();
        let m = &self.config.mobile.space;
        if m.enabled && !self.config.sync.repo.is_empty() {
            spaces.push(json!({ "name": m.name, "icon": m.icon, "mobile": true, "pick": named(&m.theme), "theme": self.config.theme(Some(&m.theme)) }));
        }
        let themes: Vec<Value> = self.config.theme_names().into_iter().map(|n| json!({ "theme": self.config.theme(Some(&ThemeRef::Named(n.clone()))), "name": n })).collect();
        json!({ "step": self.config.welcome_space_colors, "here": self.state.active_space, "spaces": spaces, "themes": themes })
    }

    /// Give a space a color: a theme's name, or one of your own. `space` None is the phone's Mobile space.
    pub(super) fn set_space_color(&mut self, space: Option<&str>, to: &Value) -> Result<(), String> {
        let to: serde_yaml::Value = serde_yaml::to_value(to).map_err(|e| e.to_string())?;
        if !color_ok(&to, &self.config) {
            return Err("There's no theme like that".into());
        }
        let write = |set: &[&str]| {
            snapshot_config("Space color");
            write_changes(&[Change { set: set.iter().map(|s| s.to_string()).collect(), to: to.clone() }]).map(|_| ()).map_err(|e| format!("Couldn't save the color: {e:#}"))
        };
        match space {
            None => write(&["mobile", "space", "theme"])?,
            Some(name) => {
                let i = self.state.space_index(name).ok_or_else(|| format!("There's no space called “{name}”"))?;
                let name = self.state.spaces[i].name.clone();
                self.state.spaces[i].theme = if self.space_cfg(i).is_some() {
                    if !crate::moving::color(&name, &to).map_err(|e| format!("Couldn't save the color: {e:#}"))? {
                        write(&["spaces", &name, "theme"])?;
                    }
                    None
                } else if let Some(n) = to.as_str() {
                    Some(n.to_string())
                } else {
                    // This space isn't in config.yaml, and its own state only holds a theme's name.
                    let own = format!("{name} color");
                    write(&["themes", &own])?;
                    Some(own)
                };
                self.dirty = true;
            }
        }
        self.reload_config();
        self.render();
        self.refresh_content_config();
        Ok(())
    }

    /// Colors that somebody picked on their phone go into the settings all your devices share.
    pub(super) fn take_phone_colors(&mut self) {
        if !self.config.mobile.space_colors {
            return;
        }
        let new = self.phone_desk.colors_to_take(&self.remote, &self.config);
        if new.is_empty() {
            return;
        }
        snapshot_config("Space color from your phone");
        for c in new {
            if let Err(e) = write_changes(std::slice::from_ref(&c)) {
                crate::log::line("spaces", format!("couldn't take a color from the phone: {e:#}"));
                continue;
            }
            if let Some(i) = self.state.spaces.iter().position(|s| c.set[0] == "spaces" && s.name == c.set[1]) {
                self.state.spaces[i].theme = None;
                self.dirty = true;
            }
        }
        self.reload_config();
        self.render();
        self.refresh_content_config();
        self.start_sync();
    }
}
