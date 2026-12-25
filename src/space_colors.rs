//! The colors of your spaces: "Space Colors" (a step of the welcome guide, also on its own), and picks that come from your
//! phone, with the spaces made, renamed and removed there. They're kept in config.yaml, so they sync. A child of app.rs (declared there) so it can use the App.

use super::{edit_config_spaces, snapshot_config, write_config_spaces, App};
use crate::config::{Theme, ThemeRef};
use crate::phone_requests::{color_ok, write_changes, Change};
use crate::space_edits::{self, Here, SpaceEdit};
use crate::sync::DeviceTabs;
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

    /// Colors and icons that somebody picked on their phone go into the settings all your devices share.
    pub(super) fn take_phone_colors(&mut self) {
        let new = self.phone_desk.colors_to_take(&self.remote, &self.config);
        if new.is_empty() {
            return;
        }
        snapshot_config("The look of a space, from your phone");
        for c in new {
            if let Err(e) = write_changes(std::slice::from_ref(&c)) {
                crate::log::line("spaces", format!("couldn't take a color from the phone: {e:#}"));
                continue;
            }
            if let Some(i) = self.state.spaces.iter().position(|s| c.set[0] == "spaces" && c.set[2] == "theme" && s.name == c.set[1]) {
                self.state.spaces[i].theme = None;
                self.dirty = true;
            }
        }
        self.reload_config();
        self.render();
        self.refresh_content_config();
        self.start_sync();
    }

    /// Spaces that somebody made, renamed or removed on their phone. Runs before the other devices' tabs are looked at, and leaves
    /// `devices` as they'd be if all of them had heard of it: an old file would bring a renamed or removed space back.
    /// `fresh`: this computer just joined. `before`: the spaces in the settings the others had, before this sync merged them.
    pub(super) fn take_phone_spaces(&mut self, devices: &mut [DeviceTabs], fresh: bool, before: Option<&[serde_yaml::Value]>) {
        let edits = space_edits::all(devices);
        if edits.is_empty() {
            return;
        }
        let was = self.phone_desk.took_spaces.clone();
        if fresh {
            space_edits::join(devices, &mut self.phone_desk.took_spaces);
        }
        let known: Vec<bool> = edits.iter().map(|(phone, e)| space_edits::known(devices, phone, e)).collect();
        let isnt_new = |took: &std::collections::BTreeMap<String, u64>, phone: &str, e: &SpaceEdit| took.get(phone).is_some_and(|t| e.at <= *t);
        if edits.iter().any(|(phone, e)| !isnt_new(&self.phone_desk.took_spaces, phone, e)) {
            // This sync may have brought settings in which another computer took them already.
            self.reload_config();
            self.state.track_changes();
        }
        let names_before: Option<Vec<String>> = before.map(|l| l.iter().map(space_edits::name_of).collect());
        let (mut stuck, mut saved): (Vec<&str>, bool) = (Vec::new(), false);
        for (one, known) in edits.iter().zip(known) {
            let (phone, e) = one;
            if !isnt_new(&self.phone_desk.took_spaces, phone, e) {
                if !self.config.mobile.space_editing || stuck.contains(&phone.as_str()) {
                    continue;
                }
                let names: Vec<String> = self.config.spaces.iter().map(|s| s.name.clone()).collect();
                let look = space_edits::Look { known, settings: &names, before: names_before.as_deref(), since: space_edits::since(&edits, e) };
                if let Err(why) = self.take_space_edit(one, &look, before.unwrap_or_default(), devices, &edits, &mut saved) {
                    crate::log::line("spaces", format!("couldn't take over a change from the phone ({}): {why}", e.kind));
                    stuck.push(phone);
                    continue;
                }
                crate::log::event("spaces", format!("from the phone: {} {}", e.kind, e.name));
                self.phone_desk.took_spaces.insert(phone.clone(), e.at);
            }
            let names: Vec<String> = self.config.spaces.iter().map(|s| s.name.clone()).collect();
            let mine = self.state.space_index(&e.to).map(|i| self.state.pages(i)).unwrap_or_default();
            space_edits::follow(devices, one, &edits, &names, mine);
        }
        if self.phone_desk.took_spaces != was {
            // The spaces first: taking something twice does no harm, and not taking it would.
            self.save();
            self.phone_desk.save();
            self.dirty = true;
            // Runs again once this one is done: the phone waits for the new settings.
            self.resync = true;
        }
    }

    /// `saved`: whether the settings are in the undo history already, once for all that a phone did.
    fn take_space_edit(&mut self, (phone, e): &(String, SpaceEdit), look: &space_edits::Look, before: &[serde_yaml::Value], devices: &[DeviceTabs], edits: &[(String, SpaceEdit)], saved: &mut bool) -> Result<(), String> {
        if !(space_edits::name_ok(&e.name) || e.kind == "remove") || (e.kind == "rename" && !space_edits::name_ok(&e.to)) {
            return Ok(());
        }
        let there = space_edits::shared(devices, edits, phone, e);
        let mine = |n: &str| {
            let i = self.state.space_index(n)?;
            let s = &self.state.spaces[i];
            Some(space_edits::Saved { at: s.pinned_modified, pages: self.state.pages(i), bare: s.pinned.is_empty() && s.kept.is_empty() && s.today.is_empty() })
        };
        let (settings, here) = space_edits::plan(e, look, mine, self.state.spaces.len(), &there);
        if settings {
            if !std::mem::replace(saved, true) {
                snapshot_config("Spaces from your phone");
            }
            let profile = e.profile.as_ref().filter(|p| self.config.profiles.iter().any(|q| q.name == **p)).cloned();
            let new = before.iter().find(|s| look.known && space_edits::name_of(s).eq_ignore_ascii_case(if e.kind == "add" { &e.name } else { &e.to }));
            write_config_spaces(|list| space_edits::change(list, e, profile.as_deref(), new)).map_err(|e| format!("{e:#}"))?;
        }
        let at = |me: &Self, n: &str| me.state.space_index(n);
        match here {
            Here::Nothing => {}
            Here::Rename => {
                if let Some(i) = at(self, &e.name) {
                    self.call_space(i, &e.to);
                }
            }
            Here::Replace => {
                if let (Some(i), Some(k)) = (at(self, &e.to), at(self, &e.name)) {
                    if self.state.active_space == i {
                        self.state.active_space = k;
                    }
                    self.forget_space(i);
                }
                if let Some(i) = at(self, &e.name) {
                    self.call_space(i, &e.to);
                }
            }
            Here::Join { own } => {
                // With what the other devices, the phone too, did in them until now.
                let both = space_edits::to_join(devices, edits, phone, e, own);
                for id in self.state.apply_remote(&both) {
                    self.drop_view(id);
                }
                if let (Some(from), Some(to)) = (at(self, &e.name), at(self, &e.to)) {
                    for id in self.state.join_spaces(from, to) {
                        self.drop_view(id);
                    }
                    if self.state.active_space == from {
                        self.state.active_space = to;
                    }
                    self.forget_space(from);
                }
            }
            Here::Remove => {
                if let Some(i) = at(self, &e.name) {
                    // The tabs that are open without being saved go on in the space that has its new name.
                    if let Some(to) = at(self, &e.to).filter(|_| e.kind == "rename") {
                        let open = std::mem::take(&mut self.state.spaces[i].today);
                        self.state.spaces[to].today.extend(open);
                        if self.state.active_space == i {
                            self.state.active_space = to;
                        }
                    }
                    self.drop_space(i);
                }
            }
        }
        self.dirty = true;
        self.reload_config();
        Ok(())
    }

    /// Give a space another name, in config.yaml too when it's there. A name that's taken changes nothing.
    pub(super) fn rename_space(&mut self, i: usize, name: &str) -> Result<(), String> {
        let old = self.state.spaces[i].name.clone();
        if name.is_empty() || name == old || self.state.space_index(name).is_some_and(|k| k != i) {
            return Ok(());
        }
        if self.space_cfg(i).is_some() {
            edit_config_spaces(&format!("rename space {old}"), |list| {
                for s in list.iter_mut().filter(|s| s.get("name").and_then(|n| n.as_str()) == Some(old.as_str())) {
                    s["name"] = serde_yaml::Value::String(name.to_string());
                }
            })
            .map_err(|e| format!("Couldn't rename it in config.yaml: {e:#}"))?;
        }
        self.call_space(i, name);
        self.reload_config();
        self.render();
        Ok(())
    }

    fn call_space(&mut self, i: usize, name: &str) {
        let old = std::mem::replace(&mut self.state.spaces[i].name, name.to_string());
        if self.state.held_spaces.remove(&old) {
            self.state.held_spaces.insert(name.to_string());
        }
        crate::moving::renamed(&old, name);
        self.dirty = true;
    }

    /// Take a space away, out of config.yaml too. Its tabs are archived. The space on screen stays, unless it's this one.
    pub(super) fn remove_space(&mut self, i: usize) -> Result<(), String> {
        let name = self.state.spaces[i].name.clone();
        // A space from config.yaml comes out of the user's list (the built-in list if they had none).
        if self.space_cfg(i).is_some() {
            edit_config_spaces(&format!("remove space {name}"), |list| list.retain(|s| s.get("name").and_then(|n| n.as_str()) != Some(name.as_str())))
                .map_err(|e| format!("Couldn't take it out of config.yaml: {e:#}"))?;
        }
        self.drop_space(i);
        self.reload_config();
        self.render();
        Ok(())
    }

    /// Its tabs go to the archive. The settings stay as they are.
    fn drop_space(&mut self, i: usize) {
        for id in self.state.order(i, false) {
            self.state.archive_tab(id);
            self.drop_view(id);
        }
        let (name, here) = (self.state.spaces[i].name.clone(), i == self.state.active_space);
        self.forget_space(i);
        self.state.held_spaces.remove(&name);
        self.dirty = true;
        crate::log::event("spaces", format!("removed space {name}"));
        if here && !self.chats_open {
            self.switch_space(self.state.active_space);
        }
    }

    /// Out of the list, with everything that counts spaces by their place.
    fn forget_space(&mut self, i: usize) {
        self.state.spaces.remove(i);
        let most = self.state.spaces.len().saturating_sub(1);
        let new_of = |k: usize| if k > i { k - 1 } else { k.min(most) };
        self.state.active_space = new_of(self.state.active_space);
        for l in self.littles.values_mut() {
            l.space = new_of(l.space);
        }
        if let Some(l) = self.ready_little.as_mut() {
            l.space = new_of(l.space);
        }
        for c in &mut self.state.closed {
            c.space = new_of(c.space);
        }
    }
}
