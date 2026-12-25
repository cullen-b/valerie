use crate::command::TabId;
use crate::config::Config;
use crate::import::{Bookmark, ImportedNode, ImportedTab, Imported};
use crate::sync::{DeviceTabs, SyncNode};
use anyhow::Result;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::Path;

pub fn now() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Tab {
    pub id: TabId,
    pub url: String,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub custom_title: Option<String>,
    #[serde(default)]
    pub favicon: Option<String>,
    /// Where a pinned tab "lives" even after you browse away inside it; this is what syncs.
    #[serde(default)]
    pub pinned_url: Option<String>,
    #[serde(default)]
    pub last_active: u64,
    /// When the user chose to keep it after being asked about a saved tab they hadn't opened in a long while.
    #[serde(default)]
    pub kept_at: u64,
    #[serde(default, skip)]
    pub playing: bool,
    #[serde(default, skip)]
    pub loading: bool,
    /// Muted from Valerie (sidebar ♪, toggle_mute), until you unmute it.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub muted: bool,
    /// The tab's last-played video/audio: "playing" | "paused" (drives the sidebar mini player).
    #[serde(default, skip)]
    pub media: Option<String>,
    /// Holds text you typed and haven't sent.
    #[serde(default, skip)]
    pub unsent: bool,
    /// The tab a link opened this one from, so several links from one page line up below it in order.
    #[serde(default, skip)]
    pub opener: Option<TabId>,
    /// Brought from another browser and not opened yet, so it isn't archived for being unused.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub imported: bool,
}

impl Tab {
    pub fn display_title(&self) -> &str {
        self.custom_title
            .as_deref()
            .filter(|s| !s.is_empty())
            .or(Some(self.title.as_str()).filter(|s| !s.is_empty()))
            .unwrap_or(&self.url)
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Node {
    Tab {
        id: TabId,
    },
    Folder {
        id: TabId,
        name: String,
        #[serde(default)]
        open: bool,
        #[serde(default)]
        children: Vec<Node>,
    },
}

/// One saved login, named by its vault and username (the password stays in the system's store).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PasswordChoice {
    pub vault: String,
    pub username: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Space {
    pub name: String,
    #[serde(default)]
    pub pinned: Vec<Node>,
    /// "Kept" tabs: a list under the pinned icons that stays until you remove it (never auto-archived).
    #[serde(default)]
    pub kept: Vec<Node>,
    #[serde(default)]
    pub today: Vec<TabId>,
    #[serde(default)]
    pub active: Option<TabId>,
    /// Tabs shown side by side in split view, one list per group (left to right). Groups stay until split up, so a
    /// pinned or kept group opens as a split again.
    #[serde(default)]
    pub splits: Vec<Vec<TabId>>,
    /// The one split older versions saved; read into `splits` by `tidy_splits`.
    #[serde(default, skip_serializing)]
    pub split: Vec<TabId>,
    #[serde(default)]
    pub theme: Option<String>,
    /// The project folder it's for (open_project), and the profile it was made with.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub folder: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub profile: Option<String>,
    /// Last local edit of the pinned tree (0 = never edited here, so it never overrides another device).
    #[serde(default)]
    pub pinned_modified: u64,
    #[serde(default)]
    pub pinned_hash: Option<String>,
}

/// A cookie pop-up button: found by `selector` when the site gives it a stable one, otherwise by its words.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct CookieButton {
    pub text: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub selector: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Archived {
    pub url: String,
    pub title: String,
    pub space: String,
    pub archived_at: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Closed {
    pub tab: Tab,
    pub space: usize,
    /// Where it was in its space's Today list, so it comes back there.
    #[serde(default)]
    pub place: Option<usize>,
    /// Tabs closed by one command have the same number here and come back together; 0 = closed by itself.
    #[serde(default, skip_serializing_if = "alone")]
    pub together: u64,
}

/// A tab that left the sidebar until a time (snooze_tab).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Snoozed {
    #[serde(flatten)]
    pub closed: Closed,
    pub until: u64,
    /// It waits for something on GitHub, and `until` is only the latest that it comes back.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub waits: Option<Waits>,
}

/// A pull request's tab that's away until its checks finish, or until something happens on it.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Waits {
    pub url: String,
    pub checks: bool,
    /// When GitHub last saw a change, as it said the first time; empty = not asked yet.
    #[serde(default)]
    pub seen: String,
}

fn alone(n: &u64) -> bool {
    *n == 0
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct LittleWindow {
    pub url: String,
    pub space: String,
    /// x, y, width, height
    pub frame: (f64, f64, f64, f64),
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Watch {
    pub id: String,
    pub url: String,
    pub title: String,
    pub condition: String,
    #[serde(default)]
    pub last: u64,
    /// A web search to watch for new results (instead of a page).
    #[serde(default)]
    pub query: String,
    /// Watch only these records (extract's items and fields), compared field by field.
    #[serde(default)]
    pub items: String,
    #[serde(default)]
    pub fields: serde_json::Value,
    /// Minutes between checks; 0 = watch.every_minutes.
    #[serde(default)]
    pub every_minutes: f64,
    /// Keep watching after it happens (a search always does).
    #[serde(default)]
    pub keep: bool,
    /// What the watched part said at the last check, and a search's results so far.
    #[serde(default)]
    pub seen: String,
    #[serde(default)]
    pub seen_urls: Vec<String>,
    /// The last few checks: when, whether anything changed, and what the agent said.
    #[serde(default)]
    pub checks: Vec<serde_json::Value>,
    /// The code the agent starts its verdict with this check, so text on the page can't pass for its answer.
    #[serde(default)]
    pub key: String,
    /// Being read now, so a slow page isn't read twice at once.
    #[serde(skip)]
    pub reading: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Download {
    pub name: String,
    pub path: String,
    pub url: String,
    pub at: u64,
    /// "" = finished, "downloading" or "failed".
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub state: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HistoryEntry {
    pub url: String,
    pub title: String,
    pub visits: u32,
    pub last: u64,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct State {
    #[serde(default)]
    pub next_id: TabId,
    /// Hidden tabs agents' web_search, fetch_page and check_page read pages in: in no list, never saved.
    #[serde(skip)]
    pub web_tabs: std::collections::BTreeSet<TabId>,
    #[serde(default)]
    pub tabs: BTreeMap<TabId, Tab>,
    #[serde(default)]
    pub spaces: Vec<Space>,
    #[serde(default)]
    pub favorites: Vec<TabId>,
    #[serde(default)]
    pub active_space: usize,
    /// Spaces that an import made and that aren't kept yet: they don't go to other devices (moving.rs).
    #[serde(default, skip_serializing_if = "std::collections::BTreeSet::is_empty")]
    pub held_spaces: std::collections::BTreeSet<String>,
    /// Tabs and folders of an import that isn't kept yet, wherever they are now: sync acts as if they weren't there.
    #[serde(default, skip_serializing_if = "std::collections::BTreeSet::is_empty")]
    pub held_tabs: std::collections::BTreeSet<TabId>,
    #[serde(default)]
    pub archive: Vec<Archived>,
    #[serde(default)]
    pub closed: Vec<Closed>,
    #[serde(default)]
    pub snoozed: Vec<Snoozed>,
    #[serde(default)]
    pub history: Vec<HistoryEntry>,
    #[serde(default)]
    pub bookmarks: Vec<Bookmark>,
    /// Last run time of each scheduled agent job.
    #[serde(default)]
    pub agent_last: BTreeMap<String, u64>,
    /// One-time tips already shown (e.g. "send_to_chats"), so each appears once ever.
    #[serde(default)]
    pub tips_shown: std::collections::BTreeSet<String>,
    /// Streaming mode is on because the user turned it on, also after a restart.
    #[serde(default)]
    pub streaming: bool,
    /// Sites where the user switched content blocking off.
    #[serde(default)]
    pub blocking_allow: Vec<String>,
    /// Origins where the user chose "Never" save passwords.
    #[serde(default)]
    pub password_never: Vec<String>,
    /// The saved login the user last picked on each site, keyed "<profile>\n<origin>" (passwords.remember_choice).
    #[serde(default)]
    pub password_choice: BTreeMap<String, PasswordChoice>,
    /// Sidebar width the user dragged to (overrides layout.sidebar_size until they pick a size again).
    #[serde(default)]
    pub sidebar_width: Option<f64>,
    /// Terminal panel height the user dragged to (overrides terminal_panel.height).
    #[serde(default)]
    pub terminal_height: Option<f64>,
    /// Split-view pane widths the user dragged to, as each tab's share of its group (missing = an equal share).
    #[serde(default)]
    pub split_widths: std::collections::HashMap<TabId, f64>,
    /// Blocks' sizes people dragged in layouts ("<layout>/<block>": pixels).
    #[serde(default)]
    pub layout_sizes: std::collections::HashMap<String, f64>,
    /// Blocks people showed or hid in layouts ("<layout>/<block>": shown).
    #[serde(default)]
    pub layout_shown: std::collections::HashMap<String, bool>,
    /// The child each stack shows ("<layout>/<stack>": child).
    #[serde(default)]
    pub layout_selected: std::collections::HashMap<String, String>,
    /// Where floating panels moved themselves ("<layout>/<block>").
    #[serde(default)]
    pub layout_spots: std::collections::HashMap<String, crate::window_layout::Spot>,
    /// Where the window was last (x, y, width, height in points), to reopen it there.
    #[serde(default)]
    pub window_frame: Option<(f64, f64, f64, f64)>,
    /// The little windows that were open (little_window.reopen).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub little_windows: Vec<LittleWindow>,
    /// The size a little window was last resized to (width, height in points), for the next one.
    #[serde(default)]
    pub little_size: Option<(f64, f64)>,
    #[serde(default)]
    pub favorites_modified: u64,
    #[serde(default)]
    pub favorites_hash: Option<String>,
    /// Zoom level per site (host), when tabs.zoom is "site".
    #[serde(default)]
    pub site_zoom: BTreeMap<String, f64>,
    /// The account each `remember_account` site last used, per profile ("Personal youtube.com" → "1").
    #[serde(default, alias = "google_accounts")]
    pub site_accounts: BTreeMap<String, String>,
    /// Sites where the user turned Valerie's dark mode on (true) or off (false), overriding pages.dark_mode.
    #[serde(default)]
    pub dark_sites: BTreeMap<String, bool>,
    /// The cookie pop-up button Valerie clicks for the user on each site (they said "Do it for me").
    #[serde(default)]
    pub cookie_buttons: BTreeMap<String, CookieButton>,
    /// Sites where Valerie already offered to answer the cookie pop-up, so it never asks twice.
    #[serde(default)]
    pub cookie_offered: std::collections::BTreeSet<String>,
    /// How much history, archive and closed tabs to keep (from the `history` settings; not saved).
    #[serde(skip)]
    pub limits: Limits,
    /// See `close_together`.
    #[serde(skip)]
    closing_together: u64,
    /// The date each task last ran ("2026-10-16").
    #[serde(default, alias = "brief_last")]
    pub task_last: BTreeMap<String, String>,
    /// When Valerie last looked for an update (unix seconds).
    #[serde(default)]
    pub update_checked: u64,
    /// The welcome guide was finished or skipped.
    #[serde(default)]
    pub welcome_done: bool,
    /// The welcome step to come back to after a restart (macOS may quit Valerie to apply a permission).
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub welcome_resume: String,
    /// Answers to "Allow this site to send notifications?" (site → allowed).
    #[serde(default)]
    pub notify_sites: BTreeMap<String, bool>,
    /// Answers to "Allow this site to use your location?" (site → allowed).
    #[serde(default)]
    pub location_sites: BTreeMap<String, bool>,
    /// Sites you let use the camera and the microphone, so they aren't asked again after a restart (`permissions.ask_once`).
    #[serde(default, skip_serializing_if = "std::collections::BTreeSet::is_empty")]
    pub camera_sites: std::collections::BTreeSet<String>,
    #[serde(default, skip_serializing_if = "std::collections::BTreeSet::is_empty")]
    pub microphone_sites: std::collections::BTreeSet<String>,
    /// Pages an agent checks in the background (Watch This Page…).
    #[serde(default)]
    pub watches: Vec<Watch>,
    /// Finished downloads, newest first.
    #[serde(default)]
    pub downloads: Vec<Download>,
    /// Browser tools each plugin's page script was allowed to use (plugin → its `permissions` when approved).
    #[serde(default)]
    pub plugin_grants: BTreeMap<String, Vec<String>>,
    /// f-hint labels the user clicked, per site, so each stays with its button (vim.remember_hints).
    #[serde(default)]
    pub hint_memory: BTreeMap<String, HintMemory>,
    /// Browser extensions the user allowed (folder name → fingerprint of the manifest they allowed).
    #[serde(default)]
    pub extension_grants: BTreeMap<String, String>,
    /// Tabs sent to other devices, and which of theirs came (sync.send_tabs).
    #[serde(default = "crate::sent_tabs::Mail::missing", deserialize_with = "crate::sent_tabs::or_nothing")]
    pub mail: crate::sent_tabs::Mail,
}


/// One site's remembered f-hint labels: (button fingerprint, label), oldest first.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct HintMemory {
    pub used: u64,
    pub labels: Vec<(String, String)>,
}

impl HintMemory {
    pub const MAX_LABELS: usize = 48;
    pub const MAX_SITES: usize = 300;
}

/// `url` without what a sign-in put in it: tokens, and the one-time code of a sign-in on its way back to a site.
fn without_codes(url: &str) -> std::borrow::Cow<'_, str> {
    const SECRET: &[&str] = &["access_token", "id_token", "refresh_token", "oauth_token", "oauth_verifier", "client_secret", "samlresponse", "session_state"];
    let Some(at) = url.find(['?', '#']) else { return url.into() };
    let key = |pair: &str| pair.split('=').next().unwrap_or("").to_ascii_lowercase();
    let parts = |t: &str| t.split(['?', '#', '&']).map(key).collect::<Vec<_>>();
    let keys = parts(&url[at + 1..]);
    let has = |k: &str| keys.iter().any(|x| x == k);
    // "code" alone is a plain word (a product's, say); with "state" it's a sign-in's.
    let code = has("code") && has("state");
    let secret = |pair: &str| {
        let k = key(pair);
        SECRET.contains(&k.as_str()) || code && (k == "code" || k == "state")
    };
    if !keys.iter().any(|k| secret(k)) {
        return url.into();
    }
    let kept = |t: &str| t.split('&').filter(|p| !secret(p)).collect::<Vec<_>>().join("&");
    let (rest, fragment) = url.split_once('#').map_or((url, None), |(r, f)| (r, Some(f)));
    let (page, query) = rest.split_once('?').map_or((rest, None), |(p, q)| (p, Some(q)));
    let mut out = page.to_string();
    for (mark, text) in [('?', query), ('#', fragment)] {
        if let Some(t) = text.map(kept).filter(|t| !t.is_empty()) {
            out.push(mark);
            out.push_str(&t);
        }
    }
    out.into()
}

/// How many history pages, archived tabs and closed tabs to keep.
#[derive(Debug, Clone, Copy)]
pub struct Limits {
    pub history: usize,
    pub archive: usize,
    pub closed: usize,
    /// Leave sign-in codes and tokens out of the addresses in history.
    pub hide_codes: bool,
    /// history.import is off.
    pub no_imported_history: bool,
}

impl Default for Limits {
    fn default() -> Self {
        Limits { history: 5000, archive: 1000, closed: 50, hide_codes: true, no_imported_history: false }
    }
}

/// Every tab id in a tree, folders included.
pub fn flat_ids(nodes: &[Node]) -> Vec<TabId> {
    let mut out = Vec::new();
    walk(nodes, &mut out, false);
    out
}

fn walk(nodes: &[Node], out: &mut Vec<TabId>, only_open: bool) {
    for n in nodes {
        match n {
            Node::Tab { id } => out.push(*id),
            Node::Folder { children, open, .. } => {
                if *open || !only_open {
                    walk(children, out, only_open)
                }
            }
        }
    }
}

/// Every id in a tree: tabs and folders.
fn all_ids(nodes: &[Node]) -> Vec<TabId> {
    let mut out = Vec::new();
    for n in nodes {
        match n {
            Node::Tab { id } => out.push(*id),
            Node::Folder { id, children, .. } => {
                out.push(*id);
                out.extend(all_ids(children));
            }
        }
    }
    out
}

fn node_id(n: &Node) -> TabId {
    match n {
        Node::Tab { id } | Node::Folder { id, .. } => *id,
    }
}

/// Put `tab` just after `after` wherever that sits in the tree.
fn insert_after(nodes: &mut Vec<Node>, after: TabId, tab: TabId) -> bool {
    if let Some(i) = nodes.iter().position(|n| matches!(n, Node::Tab { id } if *id == after)) {
        nodes.insert(i + 1, Node::Tab { id: tab });
        return true;
    }
    nodes.iter_mut().any(|n| match n {
        Node::Folder { children, .. } => insert_after(children, after, tab),
        _ => false,
    })
}

fn remove_from(nodes: &mut Vec<Node>, tab: TabId) -> bool {
    if let Some(i) = nodes.iter().position(|n| matches!(n, Node::Tab { id } if *id == tab)) {
        nodes.remove(i);
        return true;
    }
    nodes.iter_mut().any(|n| match n {
        Node::Folder { children, .. } => remove_from(children, tab),
        _ => false,
    })
}

pub fn find_folder(nodes: &mut [Node], folder: TabId) -> Option<&mut Node> {
    for n in nodes.iter_mut() {
        if matches!(n, Node::Folder { id, .. } if *id == folder) {
            return Some(n);
        }
        if let Node::Folder { children, .. } = n {
            if let Some(f) = find_folder(children, folder) {
                return Some(f);
            }
        }
    }
    None
}

/// Ids of the folders holding a tab, outermost first.
pub fn folders_holding(nodes: &[Node], tab: TabId) -> Vec<TabId> {
    for n in nodes {
        if let Node::Folder { id, children, .. } = n {
            if flat_ids(children).contains(&tab) {
                let mut v = vec![*id];
                v.extend(folders_holding(children, tab));
                return v;
            }
        }
    }
    Vec::new()
}

/// Remove a folder, returning it so its tabs can be relocated.
fn take_folder(nodes: &mut Vec<Node>, folder: TabId) -> Option<Node> {
    if let Some(i) = nodes.iter().position(|n| matches!(n, Node::Folder { id, .. } if *id == folder)) {
        return Some(nodes.remove(i));
    }
    nodes.iter_mut().find_map(|n| match n {
        Node::Folder { children, .. } => take_folder(children, folder),
        _ => None,
    })
}

fn backup_path(state: &Path) -> std::path::PathBuf {
    state.with_file_name("state.backup.json")
}

impl State {
    pub fn load(path: &Path) -> State {
        let mut found = Self::load_file(path);
        if found.mail.missing {
            found.mail = crate::sent_tabs::Mail::read_copy(path);
        }
        found
    }

    fn load_file(path: &Path) -> State {
        let read = |p: &Path| -> Result<State> { Ok(serde_json::from_slice(&std::fs::read(p)?)?) };
        read(path).unwrap_or_else(|e| {
            if !path.exists() {
                return State::default();
            }
            // The next save would write over it, so it's kept, and the last copy that could be read takes its place.
            let aside = path.with_file_name(format!("state-unreadable-{}.json", now()));
            let kept = std::fs::rename(path, &aside).is_ok();
            let copy = read(&backup_path(path));
            crate::log::line("state", format!("couldn't read {}: {e:#}; kept as {} ({kept}); {}", path.display(), aside.display(),
                if copy.is_ok() { "went back to the last good copy" } else { "no copy to go back to, so it starts empty" }));
            copy.unwrap_or_default()
        })
    }

    pub fn save(&self, path: &Path) -> Result<()> {
        if let Some(d) = path.parent() {
            std::fs::create_dir_all(d)?;
        }
        let tmp = path.with_extension("json.tmp");
        std::fs::write(&tmp, serde_json::to_vec(self)?)?;
        // What's there now could be read (`load` moves away what can't): it's the copy to go back to, for an hour.
        let copy = backup_path(path);
        let recent = std::fs::metadata(&copy).and_then(|m| m.modified()).is_ok_and(|t| t.elapsed().is_ok_and(|e| e.as_secs() < 3600));
        if !recent && path.exists() && std::fs::copy(path, &copy).is_err() {
            crate::log::line("state", "couldn't keep a copy of the last state");
        }
        std::fs::rename(tmp, path)?;
        self.mail.save_copy(path)
    }

    /// With the favorites row off (sidebar.favorites), favorites become pinned tabs in the space you're in, at the
    /// front: one Pinned section instead of two kinds of tile.
    pub fn favorites_into_pinned(&mut self) -> usize {
        let favs = std::mem::take(&mut self.favorites);
        let n = favs.len();
        if n > 0 {
            let i = self.active_space.min(self.spaces.len().saturating_sub(1));
            if let Some(sp) = self.spaces.get_mut(i) {
                for (k, id) in favs.into_iter().enumerate() {
                    sp.pinned.insert(k, Node::Tab { id });
                }
            }
            self.favorites_modified = now();
        }
        n
    }

    pub fn new_id(&mut self) -> TabId {
        self.next_id += 1;
        self.next_id
    }

    /// Make sure every configured space exists, in config order. A space created at runtime stays right after the
    /// space it followed (first if it was first), so dragging one among the configured spaces sticks.
    pub fn reconcile_spaces(&mut self, config: &Config) {
        let active = self.spaces.get(self.active_space).map(|s| s.name.clone());
        let old: Vec<String> = self.spaces.iter().map(|s| s.name.clone()).collect();
        let mut ordered: Vec<Space> = Vec::new();
        for sc in &config.spaces {
            // One whose name only changed its capitals is the same space.
            let same = |s: &Space| s.name.eq_ignore_ascii_case(&sc.name) && !config.spaces.iter().any(|c| c.name == s.name);
            let s = match self.spaces.iter().position(|s| s.name == sc.name).or_else(|| self.spaces.iter().position(same)) {
                Some(i) => Space { name: sc.name.clone(), ..self.spaces.remove(i) },
                None => Space { name: sc.name.clone(), ..Default::default() },
            };
            ordered.push(s);
        }
        for s in std::mem::take(&mut self.spaces) {
            let k = old.iter().position(|n| *n == s.name).unwrap_or(0);
            let at = k.checked_sub(1).and_then(|p| ordered.iter().position(|o| o.name == old[p])).map_or(0, |i| i + 1);
            ordered.insert(at, s);
        }
        if ordered.is_empty() {
            ordered.push(Space { name: "Home".into(), ..Default::default() });
        }
        self.spaces = ordered;
        self.active_space = active
            .and_then(|n| self.spaces.iter().position(|s| s.name == n))
            .unwrap_or(0);
        // Drop tab records nothing refers to anymore.
        let mut live: Vec<TabId> = self.favorites.clone();
        live.extend(&self.web_tabs);
        for s in &self.spaces {
            walk(&s.pinned, &mut live, false);
            walk(&s.kept, &mut live, false);
            live.extend(&s.today);
        }
        self.tabs.retain(|id, _| live.contains(id));
    }

    pub fn space(&self) -> &Space {
        &self.spaces[self.active_space]
    }

    pub fn space_mut(&mut self) -> &mut Space {
        &mut self.spaces[self.active_space]
    }

    pub fn space_index(&self, name: &str) -> Option<usize> {
        self.spaces.iter().position(|s| s.name.eq_ignore_ascii_case(name))
    }

    pub fn active_tab(&self) -> Option<TabId> {
        self.space().active.filter(|t| self.tabs.contains_key(t))
    }

    /// Tabs in sidebar order for one space: pinned, kept (inside open folders), then today.
    pub fn order(&self, space: usize, only_open: bool) -> Vec<TabId> {
        let s = &self.spaces[space];
        let mut v = Vec::new();
        walk(&s.pinned, &mut v, only_open);
        walk(&s.kept, &mut v, only_open);
        v.extend(&s.today);
        v
    }

    /// Pinned or kept: tabs that stay in the sidebar until you remove them (closing only unloads them).
    pub fn is_pinned(&self, tab: TabId) -> bool {
        self.section_of(tab).is_some_and(|s| s == "pinned" || s == "kept")
    }

    /// Which part of the sidebar holds a tab: "favorites", "pinned", "kept" or "today".
    pub fn section_of(&self, tab: TabId) -> Option<&'static str> {
        if self.favorites.contains(&tab) {
            return Some("favorites");
        }
        self.spaces.iter().find_map(|s| {
            let (mut p, mut k) = (Vec::new(), Vec::new());
            walk(&s.pinned, &mut p, false);
            walk(&s.kept, &mut k, false);
            if p.contains(&tab) {
                Some("pinned")
            } else if k.contains(&tab) {
                Some("kept")
            } else if s.today.contains(&tab) {
                Some("today")
            } else {
                None
            }
        })
    }

    /// A folder in either the pinned or kept section of any space.
    pub fn folder_mut(&mut self, folder: TabId) -> Option<&mut Node> {
        for s in &mut self.spaces {
            if let Some(f) = find_folder(&mut s.pinned, folder) {
                return Some(f);
            }
            if let Some(f) = find_folder(&mut s.kept, folder) {
                return Some(f);
            }
        }
        None
    }

    /// The space that owns a tab. Favorites belong to no space.
    pub fn space_of(&self, tab: TabId) -> Option<usize> {
        (0..self.spaces.len()).find(|&i| self.order(i, false).contains(&tab))
    }

    pub fn add_tab(&mut self, space: usize, url: &str, at_top: bool) -> TabId {
        let id = self.new_id();
        self.tabs.insert(
            id,
            Tab { id, url: url.to_string(), last_active: now(), ..Default::default() },
        );
        let today = &mut self.spaces[space].today;
        if at_top {
            today.insert(0, id);
        } else {
            today.push(id);
        }
        id
    }

    /// A tab opened from a link in `from`: right below `from` (after tabs it already opened) when `from` is a Today tab
    /// in this space, otherwise at the top of Today, just under the saved tabs.
    pub fn add_tab_below(&mut self, space: usize, url: &str, from: TabId) -> TabId {
        let id = self.add_tab(space, url, true);
        let today = &mut self.spaces[space].today;
        today.remove(0);
        let pos = match today.iter().position(|t| *t == from) {
            Some(i) => {
                let mut j = i + 1;
                while j < today.len() && self.tabs.get(&today[j]).and_then(|t| t.opener) == Some(from) {
                    j += 1;
                }
                j
            }
            None => 0,
        };
        today.insert(pos, id);
        if let Some(t) = self.tabs.get_mut(&id) {
            t.opener = Some(from);
        }
        id
    }

    /// Detach a tab from favorites, pinned trees and today lists (the Tab record stays).
    pub fn detach(&mut self, tab: TabId) {
        self.favorites.retain(|t| *t != tab);
        for s in &mut self.spaces {
            remove_from(&mut s.pinned, tab);
            remove_from(&mut s.kept, tab);
            s.today.retain(|t| *t != tab);
            if s.active == Some(tab) {
                s.active = None;
            }
        }
    }

    /// Close a tab, remembering it for reopen. Returns the tab that should become active in its space: a Today tab or
    /// a `loaded` saved one, never a sleeping saved tab (with nothing else open the space shows its start page).
    pub fn close_tab(&mut self, tab: TabId, loaded: impl Fn(TabId) -> bool) -> Option<TabId> {
        let space = self.space_of(tab).unwrap_or(self.active_space);
        let usable = |s: &Self, t: TabId| s.spaces[space].today.contains(&t) || loaded(t);
        let order: Vec<TabId> = self.order(space, true).into_iter().filter(|t| *t == tab || usable(self, *t)).collect();
        let pos = order.iter().position(|t| *t == tab);
        let was_active = self.spaces[space].active == Some(tab);
        let place = self.spaces[space].today.iter().position(|t| *t == tab);
        self.detach(tab);
        if let Some(t) = self.tabs.remove(&tab) {
            self.closed.push(Closed { tab: t, space, place, together: self.closing_together });
            self.forget_old_closed();
        }
        if !was_active {
            return self.spaces[space].active;
        }
        let order: Vec<TabId> = self.order(space, true).into_iter().filter(|t| usable(self, *t)).collect();
        let next = pos.and_then(|p| order.get(p).or_else(|| order.last()).copied());
        self.spaces[space].active = next;
        next
    }

    /// Tabs closed from now on belong to one command (`done_closing_together` ends it).
    pub fn close_together(&mut self) {
        self.closing_together = self.closed.iter().map(|c| c.together).max().unwrap_or(0) + 1;
    }

    pub fn done_closing_together(&mut self) {
        self.closing_together = 0;
    }

    /// Keeps the last `limits.closed` closings; many tabs closed by one command count once.
    fn forget_old_closed(&mut self) {
        let first = |c: &[Closed], i: usize| c[i].together == 0 || i == 0 || c[i - 1].together != c[i].together;
        while (0..self.closed.len()).filter(|i| first(&self.closed, *i)).count() > self.limits.closed.max(1) {
            let end = (1..self.closed.len()).find(|i| first(&self.closed, *i)).unwrap_or(self.closed.len());
            self.closed.drain(..end);
        }
    }

    /// How many of the last closed tabs the last closing took.
    pub fn last_closing(&self) -> usize {
        match self.closed.last() {
            Some(c) if c.together != 0 => self.closed.iter().rev().take_while(|x| x.together == c.together).count(),
            last => usize::from(last.is_some()),
        }
    }

    /// Tabs kept in the sidebar: favorites, pinned and saved ("kept"), in every space.
    pub fn saved_tabs(&self) -> Vec<TabId> {
        let mut v = self.favorites.clone();
        for s in &self.spaces {
            v.extend(flat_ids(&s.pinned));
            v.extend(flat_ids(&s.kept));
        }
        v
    }

    /// Saved tabs not opened (or kept when asked) for `days`. A tab from before Valerie tracked this starts counting
    /// now rather than looking ancient.
    pub fn unused_saved(&mut self, days: f64, now: u64) -> Vec<TabId> {
        let limit = (days * 86400.0) as u64;
        let mut out = Vec::new();
        for id in self.saved_tabs() {
            let Some(t) = self.tabs.get_mut(&id) else { continue };
            if t.last_active == 0 {
                t.last_active = now;
                continue;
            }
            if limit > 0 && now.saturating_sub(t.last_active.max(t.kept_at)) > limit {
                out.push(id);
            }
        }
        out
    }

    pub fn archive_tab(&mut self, tab: TabId) {
        let space = self.space_of(tab).map(|i| self.spaces[i].name.clone()).unwrap_or_default();
        self.detach(tab);
        if let Some(t) = self.tabs.remove(&tab) {
            self.archive.insert(
                0,
                Archived { url: t.url.clone(), title: t.display_title().to_string(), space, archived_at: now() },
            );
            self.archive.truncate(self.limits.archive);
        }
    }

    /// The split-view group holding a tab, left to right.
    pub fn split_of(&self, tab: TabId) -> Option<&Vec<TabId>> {
        self.spaces.iter().flat_map(|s| &s.splits).find(|g| g.contains(&tab))
    }

    /// Drop closed tabs and ones that left the space from split groups, and groups down to one tab.
    pub fn tidy_splits(&mut self) {
        for i in 0..self.spaces.len() {
            let mut groups = std::mem::take(&mut self.spaces[i].splits);
            let old = std::mem::take(&mut self.spaces[i].split);
            if old.len() > 1 && groups.is_empty() {
                groups.push(old);
            }
            let here = self.order(i, false);
            let mut seen = std::collections::BTreeSet::new();
            for g in &mut groups {
                g.retain(|t| (here.contains(t) || self.favorites.contains(t)) && seen.insert(*t));
            }
            groups.retain(|g| g.len() > 1);
            self.spaces[i].splits = groups;
        }
        let spaces = &self.spaces;
        self.split_widths.retain(|t, _| spaces.iter().any(|s| s.splits.iter().any(|g| g.contains(t))));
    }

    /// Put `tab` in split view beside `with` (joining its group), and next to it in the sidebar so the group moves,
    /// pins and keeps as one. False when the group already has `max` pages.
    pub fn join_split(&mut self, with: TabId, tab: TabId, max: usize) -> bool {
        if with == tab || self.split_of(with).is_some_and(|g| g.contains(&tab)) {
            return true;
        }
        let space = self.space_of(with).unwrap_or(self.active_space);
        if self.split_of(with).is_some_and(|g| g.len() >= max) {
            return false;
        }
        for s in &mut self.spaces {
            for g in &mut s.splits {
                g.retain(|t| *t != tab);
            }
        }
        let sp = &mut self.spaces[space];
        match sp.splits.iter_mut().find(|g| g.contains(&with)) {
            Some(g) => g.push(tab),
            None => sp.splits.push(vec![with, tab]),
        }
        let group = self.split_of(with).cloned().unwrap_or_default();
        // A page joining starts the group over at equal widths.
        self.split_widths.retain(|t, _| !group.contains(t));
        let last = group.iter().rev().copied().find(|t| *t != tab).unwrap_or(with);
        // Favorites live in every space, so a favorite in a split stays where it is.
        if !self.favorites.contains(&tab) && !self.favorites.contains(&last) {
            let actives: Vec<Option<TabId>> = self.spaces.iter().map(|s| s.active).collect();
            self.detach(tab);
            let sp = &mut self.spaces[space];
            if !insert_after(&mut sp.pinned, last, tab) && !insert_after(&mut sp.kept, last, tab) {
                let i = sp.today.iter().position(|t| *t == last).map_or(0, |i| i + 1);
                sp.today.insert(i, tab);
            }
            for (s, a) in self.spaces.iter_mut().zip(actives) {
                s.active = a;
            }
        }
        self.tidy_splits();
        true
    }

    /// Split up the group holding a tab (its tabs stay where they are).
    pub fn unsplit(&mut self, tab: TabId) {
        for s in &mut self.spaces {
            s.splits.retain(|g| !g.contains(&tab));
        }
    }

    pub fn pin(&mut self, tab: TabId) {
        let space = self.space_of(tab).unwrap_or(self.active_space);
        let active = self.spaces[space].active;
        self.detach(tab);
        self.spaces[space].pinned.push(Node::Tab { id: tab });
        self.spaces[space].active = active;
    }

    pub fn unpin(&mut self, tab: TabId) {
        let space = self.space_of(tab).unwrap_or(self.active_space);
        let active = self.spaces[space].active;
        self.detach(tab);
        self.spaces[space].today.insert(0, tab);
        self.spaces[space].active = active;
    }

    pub fn delete_folder(&mut self, folder: TabId) {
        for s in &mut self.spaces {
            if let Some(Node::Folder { children, .. }) = take_folder(&mut s.pinned, folder) {
                s.pinned.extend(children);
                return;
            }
            if let Some(Node::Folder { children, .. }) = take_folder(&mut s.kept, folder) {
                s.kept.extend(children);
                return;
            }
        }
    }

    /// The space and section ("pinned" or "kept") holding a folder.
    fn folder_place(&self, folder: TabId) -> Option<(usize, &'static str)> {
        self.spaces.iter().enumerate().find_map(|(i, s)| {
            if all_ids(&s.pinned).contains(&folder) {
                Some((i, "pinned"))
            } else if all_ids(&s.kept).contains(&folder) {
                Some((i, "kept"))
            } else {
                None
            }
        })
    }

    /// Move tabs and folders together, in the order given, into space `dest`: into `folder`, or `section` (pinned |
    /// kept | today), or favorites. `index` is a position in that list as it is now. Without a section or folder each
    /// item keeps the kind of section it was in. Folders take what's in them along, and can't go into today,
    /// favorites or themselves. Returns every tab that moved with the space it came from.
    pub fn move_items(&mut self, ids: &[TabId], dest: usize, folder: Option<TabId>, section: Option<&str>, favorite: bool, index: Option<usize>) -> Vec<(TabId, Option<usize>)> {
        let mut inside: BTreeMap<TabId, Vec<TabId>> = BTreeMap::new();
        for &id in ids {
            if let Some(Node::Folder { children, .. }) = self.folder_mut(id) {
                let v = all_ids(children);
                inside.insert(id, v);
            }
        }
        let sp = &mut self.spaces[dest];
        let folder = folder.filter(|f| find_folder(&mut sp.pinned, *f).or_else(|| find_folder(&mut sp.kept, *f)).is_some());
        let to_fixed = if favorite { Some("favorites") } else if folder.is_some() { Some("folder") } else { section };
        let mut items: Vec<(TabId, &'static str, Option<usize>)> = Vec::new();
        for &id in ids {
            if items.iter().any(|i| i.0 == id) || inside.values().any(|v| v.contains(&id)) {
                continue;
            }
            match inside.get(&id) {
                Some(v) => {
                    if matches!(to_fixed, Some("favorites" | "today")) || folder.is_some_and(|f| f == id || v.contains(&f)) {
                        continue;
                    }
                    let Some((from, kind)) = self.folder_place(id) else { continue };
                    items.push((id, kind, Some(from)));
                }
                None if self.tabs.contains_key(&id) => {
                    let kind = match self.section_of(id) {
                        Some(k @ ("pinned" | "kept")) => k,
                        _ => "today",
                    };
                    items.push((id, kind, self.space_of(id)));
                }
                None => {}
            }
        }
        // Where the group lands: before the first item at `index` that isn't moving.
        let sp = &mut self.spaces[dest];
        let list: Vec<TabId> = match (to_fixed, folder) {
            (_, Some(f)) => match find_folder(&mut sp.pinned, f).or_else(|| find_folder(&mut sp.kept, f)) {
                Some(Node::Folder { children, .. }) => children.iter().map(node_id).collect(),
                _ => vec![],
            },
            (Some("favorites"), _) => self.favorites.clone(),
            (Some("pinned"), _) => sp.pinned.iter().map(node_id).collect(),
            (Some("kept"), _) => sp.kept.iter().map(node_id).collect(),
            _ => sp.today.clone(),
        };
        let anchor = index.and_then(|i| list.get(i..)).and_then(|rest| rest.iter().copied().find(|id| !items.iter().any(|m| m.0 == *id)));
        let mut moved = Vec::new();
        let mut nodes = Vec::new();
        for &(id, _, from) in &items {
            if let Some(v) = inside.get(&id) {
                moved.extend(v.iter().copied().filter(|t| self.tabs.contains_key(t)).map(|t| (t, from)));
                let taken = self.spaces.iter_mut().find_map(|s| take_folder(&mut s.pinned, id).or_else(|| take_folder(&mut s.kept, id)));
                nodes.push(taken);
            } else {
                moved.push((id, from));
                self.detach(id);
                nodes.push(Some(Node::Tab { id }));
            }
        }
        let mut cursor: BTreeMap<&str, usize> = BTreeMap::new();
        for ((id, kind, _), node) in items.iter().zip(nodes) {
            let Some(node) = node else { continue };
            let to = to_fixed.filter(|t| matches!(*t, "favorites" | "folder" | "pinned" | "kept")).unwrap_or(if to_fixed.is_some() { "today" } else { kind });
            let start = |list: Vec<TabId>| {
                let end = if index.is_some() || to != "today" { list.len() } else { 0 };
                anchor.and_then(|a| list.iter().position(|x| *x == a)).unwrap_or(end)
            };
            let sp = &mut self.spaces[dest];
            match to {
                "favorites" | "today" => {
                    let list = if to == "favorites" { &mut self.favorites } else { &mut sp.today };
                    let c = cursor.entry(to).or_insert_with(|| start(list.clone()));
                    list.insert(*c, *id);
                    *c += 1;
                }
                _ => {
                    let list = match folder.filter(|_| to == "folder") {
                        Some(f) => match find_folder(&mut sp.pinned, f).or_else(|| find_folder(&mut sp.kept, f)) {
                            Some(Node::Folder { children, open, .. }) => {
                                *open = true;
                                children
                            }
                            _ => continue,
                        },
                        None if to == "pinned" => &mut sp.pinned,
                        None => &mut sp.kept,
                    };
                    let c = cursor.entry(to).or_insert_with(|| start(list.iter().map(node_id).collect()));
                    list.insert(*c, node);
                    *c += 1;
                }
            }
        }
        moved
    }

    pub fn record_visit(&mut self, url: &str, title: &str) {
        if url.is_empty() || url.starts_with("about:") {
            return;
        }
        let url = &*if self.limits.hide_codes { without_codes(url) } else { url.into() };
        if let Some(i) = self.history.iter().position(|h| h.url == url) {
            let h = &mut self.history[i];
            h.visits += 1;
            h.last = now();
            if !title.is_empty() {
                h.title = title.to_string();
            }
            if i > 0 {
                self.history[..=i].rotate_right(1);
            }
        } else {
            self.history.insert(
                0,
                HistoryEntry { url: url.into(), title: title.into(), visits: 1, last: now() },
            );
            self.history.truncate(self.limits.history);
        }
    }

    pub fn update_history_title(&mut self, url: &str, title: &str) {
        let url = &*if self.limits.hide_codes { without_codes(url) } else { url.into() };
        if let Some(h) = self.history.iter_mut().find(|h| h.url == url) {
            h.title = title.to_string();
        }
    }

    /// Rows for the command bar from history and the archive past the newest `pages` and `tabs`: every word typed is in the title or
    /// the address, the pages visited most first.
    pub fn older_pages(&self, query: &str, pages: usize, tabs: usize) -> Vec<serde_json::Value> {
        let words: Vec<String> = query.to_lowercase().split_whitespace().map(str::to_string).collect();
        if words.is_empty() {
            return Vec::new();
        }
        let fits = |title: &str, url: &str| {
            let (title, url) = (title.to_lowercase(), url.to_lowercase());
            words.iter().all(|w| title.contains(w.as_str()) || url.contains(w.as_str()))
        };
        let mut found: Vec<&HistoryEntry> = self.history.iter().skip(pages).filter(|h| fits(&h.title, &h.url)).collect();
        found.sort_by_key(|h| std::cmp::Reverse(h.visits));
        let row = |h: &HistoryEntry| serde_json::json!({ "kind": "history", "title": h.title, "url": h.url, "visits": h.visits });
        let old_tab = |a: &Archived| serde_json::json!({ "kind": "archived", "title": a.title, "url": a.url, "sub": format!("Archived from {}", a.space) });
        found.into_iter().take(30).map(row).chain(self.archive.iter().skip(tabs).filter(|a| fits(&a.title, &a.url)).take(10).map(old_tab)).collect()
    }

    /// Merge imported data: spaces with matching names get their pinned/today tabs appended, new spaces are added.
    pub fn apply_import(&mut self, source: &str, imp: Imported) -> String {
        let mut n_tabs = 0;
        for (i, isp) in imp.spaces.into_iter().enumerate() {
            let name = if isp.title.trim().is_empty() { format!("{source} {}", i + 1) } else { isp.title.clone() };
            let idx = match self.space_index(&name) {
                Some(i) => i,
                None => {
                    self.spaces.push(Space { name, ..Default::default() });
                    self.spaces.len() - 1
                }
            };
            // Importing again brings only what's new.
            let here: std::collections::HashSet<String> = self.order(idx, false).iter().filter_map(|t| self.tabs.get(t)).map(|t| t.url.clone()).collect();
            let new = without_tabs(&isp.pinned, &here);
            let pinned = self.import_nodes(&new, &mut n_tabs);
            self.spaces[idx].pinned.extend(pinned);
            for t in isp.tabs.iter().filter(|t| !here.contains(&t.url)) {
                let id = self.import_tab(t);
                n_tabs += 1;
                self.spaces[idx].today.push(id);
            }
        }
        let mut favs = Vec::new();
        flatten(&imp.favorites, &mut favs);
        for t in &favs {
            if self.favorites.iter().any(|f| self.tabs.get(f).is_some_and(|x| x.url == t.url)) {
                continue;
            }
            let id = self.import_tab(t);
            n_tabs += 1;
            self.favorites.push(id);
        }
        let n_bm = imp.bookmarks.len();
        for b in imp.bookmarks {
            if !self.bookmarks.iter().any(|x| x.url == b.url) {
                self.bookmarks.push(b);
            }
        }
        let n_pages = self.import_history(imp.history);
        let pages = if n_pages > 0 { format!(", and {n_pages} pages of history,") } else { String::new() };
        format!("Imported {n_tabs} tabs and {n_bm} bookmarks{pages} from {source}")
    }

    /// An address as history keeps it.
    pub fn kept_address(&self, url: &str) -> String {
        if self.limits.hide_codes { without_codes(url).into_owned() } else { url.to_string() }
    }

    /// Pages from another browser's history take their place among yours by date (history.import). How many were new.
    fn import_history(&mut self, pages: Vec<crate::import::Visited>) -> usize {
        if self.limits.no_imported_history {
            return 0;
        }
        let mut at: std::collections::HashMap<String, usize> = self.history.iter().enumerate().map(|(i, h)| (h.url.clone(), i)).collect();
        let before = self.history.len();
        for p in pages {
            let url = if self.limits.hide_codes { without_codes(&p.url).into_owned() } else { p.url };
            // Known already: the larger count, so importing twice doesn't double it.
            if let Some(h) = at.get(&url).and_then(|i| self.history.get_mut(*i)) {
                h.visits = h.visits.max(p.visits);
                h.last = h.last.max(p.last);
                continue;
            }
            at.insert(url.clone(), self.history.len());
            self.history.push(HistoryEntry { url, title: p.title, visits: p.visits, last: p.last });
        }
        let new = self.history.len() - before;
        self.history.sort_by(|a, b| b.last.cmp(&a.last));
        self.history.truncate(self.limits.history);
        new
    }

    fn import_tab(&mut self, t: &ImportedTab) -> TabId {
        let id = self.new_id();
        self.tabs.insert(
            id,
            Tab { id, url: t.url.clone(), title: t.title.clone(), last_active: now(), ..Default::default() },
        );
        id
    }

    fn import_nodes(&mut self, nodes: &[ImportedNode], n: &mut usize) -> Vec<Node> {
        nodes
            .iter()
            .map(|node| match node {
                ImportedNode::Tab(t) => {
                    *n += 1;
                    Node::Tab { id: self.import_tab(t) }
                }
                ImportedNode::Folder { title, children } => {
                    let id = self.new_id();
                    let children = self.import_nodes(children, n);
                    Node::Folder { id, name: title.clone(), open: false, children }
                }
            })
            .collect()
    }
}

/// These, but for the tabs whose addresses are in `here`, and the folders which that empties.
fn without_tabs(nodes: &[ImportedNode], here: &std::collections::HashSet<String>) -> Vec<ImportedNode> {
    nodes
        .iter()
        .filter_map(|n| match n {
            ImportedNode::Tab(t) => (!here.contains(&t.url)).then(|| n.clone()),
            ImportedNode::Folder { title, children } => {
                let left = without_tabs(children, here);
                (!left.is_empty() || children.is_empty()).then(|| ImportedNode::Folder { title: title.clone(), children: left })
            }
        })
        .collect()
}

fn flatten(nodes: &[ImportedNode], out: &mut Vec<ImportedTab>) {
    for n in nodes {
        match n {
            ImportedNode::Tab(t) => out.push(t.clone()),
            ImportedNode::Folder { children, .. } => flatten(children, out),
        }
    }
}

/// Puts nodes at the end of the folders they were in, as far as those are still there.
fn put_back(nodes: &mut Vec<Node>, held: Vec<(Vec<String>, Node)>) {
    fn put(nodes: &mut Vec<Node>, path: &[String], n: Node) {
        if let Some((first, rest)) = path.split_first() {
            if let Some(Node::Folder { children, .. }) = nodes.iter_mut().find(|x| matches!(x, Node::Folder { name, .. } if name == first)) {
                return put(children, rest, n);
            }
        }
        nodes.push(n);
    }
    held.into_iter().for_each(|(path, n)| put(nodes, &path, n));
}

fn tree_hash(nodes: &[SyncNode]) -> String {
    // Titles drift as pages load, so only structure, URLs and custom names count as edits.
    fn strip(n: &SyncNode) -> serde_json::Value {
        match n {
            SyncNode::Tab { url, custom_title, .. } => serde_json::json!([url, custom_title]),
            SyncNode::Folder { name, children } => serde_json::json!([name, children.iter().map(strip).collect::<Vec<_>>()]),
        }
    }
    crate::blocking::hash(&serde_json::Value::Array(nodes.iter().map(strip).collect()).to_string())
}

impl State {
    fn sync_tab(&self, id: TabId) -> Option<SyncNode> {
        let t = self.tabs.get(&id).filter(|_| !self.held_tabs.contains(&id))?;
        Some(SyncNode::Tab {
            title: t.title.clone(),
            url: t.pinned_url.clone().unwrap_or_else(|| t.url.clone()),
            custom_title: t.custom_title.clone(),
        })
    }

    pub fn sync_tree(&self, nodes: &[Node]) -> Vec<SyncNode> {
        nodes
            .iter()
            .filter_map(|n| match n {
                Node::Tab { id } => self.sync_tab(*id),
                Node::Folder { id, name, children, .. } => {
                    let children = self.sync_tree(children);
                    // A held folder only goes along for something of the person's own in it.
                    (!children.is_empty() || !self.held_tabs.contains(id)).then(|| SyncNode::Folder { name: name.clone(), children })
                }
            })
            .collect()
    }

    /// Takes the held tabs and folders out of these nodes, each with the names of the folders it was in.
    fn without_held(&self, nodes: Vec<Node>, path: &[String], held: &mut Vec<(Vec<String>, Node)>) -> Vec<Node> {
        let mut rest = Vec::new();
        for n in nodes {
            match n {
                Node::Tab { id } if self.held_tabs.contains(&id) => held.push((path.to_vec(), n)),
                Node::Folder { id, .. } if self.held_tabs.contains(&id) && self.sync_tree(std::slice::from_ref(&n)).is_empty() => held.push((path.to_vec(), n)),
                Node::Folder { id, name, open, children } => {
                    let inside: Vec<String> = path.iter().chain([&name]).cloned().collect();
                    let children = self.without_held(children, &inside, held);
                    rest.push(Node::Folder { id, name, open, children });
                }
                n => rest.push(n),
            }
        }
        rest
    }

    /// Imported spaces, tabs and folders are kept: where they are counts as edited now, so the other devices take them.
    pub fn release(&mut self, names: &[String], ids: &std::collections::BTreeSet<TabId>) {
        let ids: std::collections::BTreeSet<TabId> = ids.intersection(&self.held_tabs).copied().collect();
        let changed: Vec<usize> = (0..self.spaces.len())
            .filter(|&i| {
                let s = &self.spaces[i];
                (names.contains(&s.name) && self.held_spaces.contains(&s.name)) || all_ids(&s.pinned).iter().chain(&all_ids(&s.kept)).any(|id| ids.contains(id))
            })
            .collect();
        self.held_spaces.retain(|n| !names.contains(n));
        self.held_tabs.retain(|t| !ids.contains(t));
        for i in changed {
            let h = self.space_hash(i);
            let s = &mut self.spaces[i];
            (s.pinned_hash, s.pinned_modified) = (Some(h), now());
        }
        if self.favorites.iter().any(|t| ids.contains(t)) {
            (self.favorites_hash, self.favorites_modified) = (Some(tree_hash(&self.favorites_tree())), now());
        }
    }

    /// Pinned and kept together, for change detection (an edit to either counts as an edit to the space).
    fn space_hash(&self, i: usize) -> String {
        let s = &self.spaces[i];
        let mut t = self.sync_tree(&s.pinned);
        t.push(SyncNode::Folder { name: "\u{1}kept".into(), children: self.sync_tree(&s.kept) });
        tree_hash(&t)
    }

    pub fn favorites_tree(&self) -> Vec<SyncNode> {
        self.favorites.iter().filter_map(|id| self.sync_tab(*id)).collect()
    }

    /// The pages of a space's saved tabs.
    pub fn pages(&self, i: usize) -> std::collections::BTreeSet<String> {
        let mut ids = all_ids(&self.spaces[i].pinned);
        ids.extend(all_ids(&self.spaces[i].kept));
        ids.iter().filter_map(|id| self.tabs.get(id)).map(|t| t.pinned_url.clone().unwrap_or_else(|| t.url.clone())).collect()
    }

    /// Everything in the space at `from` goes into the one at `to` as well, as an edit that's newer than both. Returns the saved
    /// tabs that were there already, which are gone.
    pub fn join_spaces(&mut self, from: usize, to: usize) -> Vec<TabId> {
        fn new(nodes: Vec<Node>, twice: &[TabId]) -> Vec<Node> {
            nodes
                .into_iter()
                .filter_map(|n| match n {
                    Node::Tab { id } => (!twice.contains(&id)).then_some(Node::Tab { id }),
                    Node::Folder { id, name, open, children } => {
                        let was = children.is_empty();
                        let children = new(children, twice);
                        (was || !children.is_empty()).then_some(Node::Folder { id, name, open, children })
                    }
                })
                .collect()
        }
        let there = self.pages(to);
        let mut s = std::mem::take(&mut self.spaces[from]);
        let twice: Vec<TabId> = all_ids(&s.pinned)
            .into_iter()
            .chain(all_ids(&s.kept))
            .filter(|id| self.tabs.get(id).is_some_and(|t| there.contains(t.pinned_url.as_ref().unwrap_or(&t.url))))
            .collect();
        (s.pinned, s.kept) = (new(s.pinned, &twice), new(s.kept, &twice));
        for split in &mut s.splits {
            split.retain(|id| !twice.contains(id));
        }
        s.splits.retain(|l| l.len() > 1);
        self.tabs.retain(|id, _| !twice.contains(id));
        let t = &mut self.spaces[to];
        t.pinned.extend(s.pinned);
        t.kept.extend(s.kept);
        t.today.extend(s.today);
        t.splits.extend(s.splits);
        let after = s.pinned_modified.max(t.pinned_modified) + 1;
        let h = self.space_hash(to);
        let t = &mut self.spaces[to];
        (t.pinned_hash, t.pinned_modified) = (Some(h), now().max(after));
        twice
    }

    /// Note local edits to pinned trees and favorites. The first observation only records a baseline.
    pub fn track_changes(&mut self) -> bool {
        let mut pinned_ids = self.favorites.clone();
        for s in &self.spaces {
            walk(&s.pinned, &mut pinned_ids, false);
            walk(&s.kept, &mut pinned_ids, false);
        }
        for id in pinned_ids {
            if let Some(t) = self.tabs.get_mut(&id) {
                if t.pinned_url.is_none() {
                    t.pinned_url = Some(t.url.clone());
                }
            }
        }
        let mut changed = false;
        for i in 0..self.spaces.len() {
            let h = self.space_hash(i);
            let s = &mut self.spaces[i];
            match &s.pinned_hash {
                Some(old) if *old == h => {}
                Some(_) => {
                    s.pinned_hash = Some(h);
                    s.pinned_modified = now();
                    changed = true;
                }
                None => s.pinned_hash = Some(h),
            }
        }
        let h = tree_hash(&self.favorites_tree());
        match &self.favorites_hash {
            Some(old) if *old == h => {}
            Some(_) => {
                self.favorites_hash = Some(h);
                self.favorites_modified = now();
                changed = true;
            }
            None => self.favorites_hash = Some(h),
        }
        changed
    }

    /// Rebuild nodes from a synced tree, reusing local tabs with the same URL. Returns the new nodes.
    fn adopt(&mut self, tree: &[SyncNode], pool: &mut Vec<(String, TabId)>, folders: &[(String, bool)]) -> Vec<Node> {
        tree.iter()
            .map(|n| match n {
                SyncNode::Tab { title, url, custom_title } => {
                    let id = match pool.iter().position(|(u, _)| u == url) {
                        Some(i) => pool.remove(i).1,
                        None => {
                            let id = self.new_id();
                            self.tabs.insert(id, Tab { id, url: url.clone(), title: title.clone(), last_active: now(), ..Default::default() });
                            id
                        }
                    };
                    if let Some(t) = self.tabs.get_mut(&id) {
                        t.pinned_url = Some(url.clone());
                        t.custom_title = custom_title.clone();
                    }
                    Node::Tab { id }
                }
                SyncNode::Folder { name, children } => {
                    let id = self.new_id();
                    let open = folders.iter().any(|(n, o)| n == name && *o);
                    Node::Folder { id, name: name.clone(), open, children: self.adopt(children, pool, folders) }
                }
            })
            .collect()
    }

    fn pool_of(&self, nodes: &[Node]) -> (Vec<(String, TabId)>, Vec<(String, bool)>) {
        fn folders(nodes: &[Node], out: &mut Vec<(String, bool)>) {
            for n in nodes {
                if let Node::Folder { name, open, children, .. } = n {
                    out.push((name.clone(), *open));
                    folders(children, out);
                }
            }
        }
        let mut ids = Vec::new();
        walk(nodes, &mut ids, false);
        let pool = ids.into_iter().filter_map(|id| self.tabs.get(&id).map(|t| (t.pinned_url.clone().unwrap_or_else(|| t.url.clone()), id))).collect();
        let mut f = Vec::new();
        folders(nodes, &mut f);
        (pool, f)
    }

    /// Adopt any pinned tree or favorites edited more recently on another device. Returns tabs that went away.
    pub fn apply_remote(&mut self, devices: &[DeviceTabs]) -> Vec<TabId> {
        let mut removed = Vec::new();
        let mut gone: Vec<(Option<Tab>, String)> = Vec::new();
        let mut names: Vec<String> = Vec::new();
        for d in devices {
            for s in &d.spaces {
                if !names.contains(&s.name) {
                    names.push(s.name.clone());
                }
            }
        }
        for name in names {
            let Some(best) = devices.iter().flat_map(|d| d.spaces.iter()).filter(|s| s.name == name).max_by_key(|s| s.modified) else { continue };
            if best.modified == 0 || self.held_spaces.iter().any(|h| h.eq_ignore_ascii_case(&name)) {
                continue;
            }
            let idx = match self.space_index(&name) {
                Some(i) => i,
                None if !best.tree.is_empty() => {
                    self.spaces.push(Space { name: name.clone(), ..Default::default() });
                    self.spaces.len() - 1
                }
                None => continue,
            };
            if best.modified <= self.spaces[idx].pinned_modified {
                continue;
            }
            let (mut held, mut held_kept) = (Vec::new(), Vec::new());
            let old = std::mem::take(&mut self.spaces[idx].pinned);
            let mut old = self.without_held(old, &[], &mut held);
            let old_kept = std::mem::take(&mut self.spaces[idx].kept);
            old.extend(self.without_held(old_kept, &[], &mut held_kept));
            let (mut pool, folders) = self.pool_of(&old);
            let mut pinned = self.adopt(&best.tree, &mut pool, &folders);
            let mut kept = self.adopt(&best.kept, &mut pool, &folders);
            put_back(&mut pinned, held);
            put_back(&mut kept, held_kept);
            self.spaces[idx].pinned = pinned;
            self.spaces[idx].kept = kept;
            let h = self.space_hash(idx);
            let s = &mut self.spaces[idx];
            s.pinned_hash = Some(h);
            s.pinned_modified = best.modified;
            for (_, id) in pool {
                if s.active == Some(id) {
                    s.active = None;
                }
                gone.push((self.tabs.remove(&id), s.name.clone()));
                removed.push(id);
            }
        }
        if let Some(best) = devices.iter().max_by_key(|d| d.favorites_modified) {
            if best.favorites_modified > self.favorites_modified {
                let (held, old): (Vec<TabId>, Vec<TabId>) = self.favorites.iter().partition(|id| self.held_tabs.contains(id));
                let old: Vec<Node> = old.into_iter().map(|id| Node::Tab { id }).collect();
                let (mut pool, _) = self.pool_of(&old);
                let nodes = self.adopt(&best.favorites, &mut pool, &[]);
                self.favorites = nodes.iter().filter_map(|n| if let Node::Tab { id } = n { Some(*id) } else { None }).chain(held).collect();
                self.favorites_hash = Some(tree_hash(&self.favorites_tree()));
                self.favorites_modified = best.favorites_modified;
                for (_, id) in pool {
                    for s in &mut self.spaces {
                        if s.active == Some(id) {
                            s.active = None;
                        }
                    }
                    gone.push((self.tabs.remove(&id), String::new()));
                    removed.push(id);
                }
            }
        }
        // Two devices may have changed the same pins at once: what one of them lost can still be found in the archive.
        for (tab, space) in gone {
            let Some(t) = tab else { continue };
            let url = t.pinned_url.clone().unwrap_or_else(|| t.url.clone());
            if url.starts_with("http") && !self.tabs.values().any(|x| x.url == url || x.pinned_url.as_ref() == Some(&url)) {
                self.archive.insert(0, Archived { title: t.display_title().to_string(), url, space, archived_at: now() });
            }
        }
        self.archive.truncate(self.limits.archive);
        removed
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn state() -> State {
        let mut s = State::default();
        s.spaces.push(Space { name: "A".into(), ..Default::default() });
        s
    }

    #[test]
    fn many_tabs_closed_at_once_count_as_one_closing() {
        let mut s = state();
        s.limits.closed = 2;
        let tab = |s: &mut State, n: u64| {
            s.tabs.insert(n, Tab { id: n, ..Default::default() });
            s.spaces[0].today.push(n);
        };
        (1..=9).for_each(|n| tab(&mut s, n));
        s.close_tab(1, |_| false);
        s.close_tab(2, |_| false);
        s.close_together();
        (3..=7).for_each(|n| drop(s.close_tab(n, |_| false)));
        s.done_closing_together();
        assert_eq!((s.closed.len(), s.last_closing()), (6, 5));
        s.close_tab(8, |_| false);
        assert_eq!((s.closed.len(), s.last_closing()), (6, 1));
        s.close_tab(9, |_| false);
        assert_eq!(s.closed.iter().map(|c| c.tab.id).collect::<Vec<_>>(), [8, 9]);
    }

    #[test]
    fn pins_that_another_device_replaced_are_in_the_archive() {
        let mut s = state();
        let i = s.space_index("Home").unwrap_or(0);
        let name = s.spaces[i].name.clone();
        s.apply_remote(&[device(vec![synced(&name, &["https://a.com/", "https://b.com/"], 10)])]);
        s.apply_remote(&[device(vec![synced(&name, &["https://b.com/", "https://c.com/"], 20)])]);
        let kept: Vec<&str> = s.archive.iter().map(|a| a.url.as_str()).collect();
        assert!(kept.contains(&"https://a.com/") && !kept.contains(&"https://b.com/"), "{kept:?}");
    }

    #[test]
    fn a_damaged_file_is_kept_and_the_last_good_copy_comes_back() {
        let dir = std::env::temp_dir().join(format!("valerie-state-{}", crate::crypt::hex(&crate::crypt::random::<6>())));
        let file = dir.join("state.json");
        let named = |n: &str| super::State { spaces: vec![super::Space { name: n.into(), ..Default::default() }], ..Default::default() };
        assert!(super::State::load(&file).spaces.is_empty());
        named("Home").save(&file).unwrap();
        named("Work").save(&file).unwrap(); // copies "Home" first
        assert_eq!(super::State::load(&file).spaces[0].name, "Work");
        std::fs::write(&file, "{ \"spaces\": [").unwrap();
        assert_eq!(super::State::load(&file).spaces[0].name, "Home");
        let kept = std::fs::read_dir(&dir).unwrap().flatten().find(|f| f.file_name().to_string_lossy().starts_with("state-unreadable-")).unwrap();
        assert_eq!(std::fs::read_to_string(kept.path()).unwrap(), "{ \"spaces\": [");
        std::fs::remove_dir_all(dir).unwrap();
    }

    /// Links open right below their tab, in the order they were opened; from a saved tab, at the top of Today.
    #[test]
    fn link_tabs_open_below_their_tab() {
        let mut s = state();
        let [a, b] = ["a", "b"].map(|u| s.add_tab(0, &format!("https://{u}"), false));
        let x = s.add_tab_below(0, "https://x", a);
        let y = s.add_tab_below(0, "https://y", a);
        let z = s.add_tab_below(0, "https://z", x);
        assert_eq!(s.spaces[0].today, vec![a, x, z, y, b]);
        s.pin(b);
        let w = s.add_tab_below(0, "https://w", b);
        assert_eq!(s.spaces[0].today, vec![w, a, x, z, y]);
    }

    /// Only pinned, kept and favorite tabs unopened for the whole period count; keeping one restarts its clock, and a
    /// tab from before Valerie tracked this starts counting now.
    #[test]
    fn finds_saved_tabs_nobody_opens() {
        let mut s = state();
        let day = 86400;
        let now = 400 * day;
        let ids: Vec<TabId> = (0..5).map(|i| s.add_tab(0, &format!("https://site{i}.com"), false)).collect();
        for &id in &ids[..4] {
            s.pin(id);
        }
        s.tabs.get_mut(&ids[0]).unwrap().last_active = now - 100 * day; // pinned, old: asked about
        s.tabs.get_mut(&ids[1]).unwrap().last_active = now - 10 * day; // pinned, recent
        s.tabs.get_mut(&ids[2]).unwrap().last_active = now - 100 * day; // pinned, old, but kept when asked
        s.tabs.get_mut(&ids[2]).unwrap().kept_at = now - 5 * day;
        s.tabs.get_mut(&ids[3]).unwrap().last_active = 0; // from before this was tracked
        s.tabs.get_mut(&ids[4]).unwrap().last_active = now - 100 * day; // a Today tab: not saved
        assert_eq!(s.unused_saved(90.0, now), vec![ids[0]]);
        assert_eq!(s.tabs[&ids[3]].last_active, now);
        s.archive_tab(ids[0]);
        assert!(s.unused_saved(90.0, now).is_empty() && s.archive[0].url == "https://site0.com");
    }

    #[test]
    fn close_activates_neighbour_and_reopen_remembers() {
        let mut s = state();
        let a = s.add_tab(0, "https://a", false);
        let b = s.add_tab(0, "https://b", false);
        let c = s.add_tab(0, "https://c", false);
        s.spaces[0].active = Some(b);
        assert_eq!(s.close_tab(b, |_| false), Some(c));
        assert_eq!(s.close_tab(c, |_| false), Some(a));
        assert_eq!(s.closed.len(), 2);
        assert_eq!((s.closed[0].place, s.closed[1].place), (Some(1), Some(1)));
    }

    #[test]
    fn closing_last_open_tab_skips_sleeping_saved_tabs() {
        let mut s = state();
        let saved = s.add_tab(0, "https://youtube.com", false);
        s.pin(saved);
        let a = s.add_tab(0, "https://a", false);
        s.spaces[0].active = Some(a);
        assert_eq!(s.close_tab(a, |_| false), None);
        assert_eq!(s.spaces[0].active, None);
        let b = s.add_tab(0, "https://b", false);
        s.spaces[0].active = Some(b);
        assert_eq!(s.close_tab(b, |t| t == saved), Some(saved));
    }

    fn device(spaces: Vec<crate::sync::SyncedSpace>) -> DeviceTabs {
        DeviceTabs { device: "other".into(), id: "other".into(), updated: 1, spaces, favorites: vec![], favorites_modified: 0, asks: vec![], answers: vec![], shortcuts: vec![], ..Default::default() }
    }

    fn synced(name: &str, urls: &[&str], modified: u64) -> crate::sync::SyncedSpace {
        crate::sync::SyncedSpace {
            name: name.into(),
            pinned: vec![],
            tabs: vec![],
            tree: urls.iter().map(|u| SyncNode::Tab { title: String::new(), url: u.to_string(), custom_title: None }).collect(),
            kept: vec![],
            modified,
        }
    }

    #[test]
    fn sync_newest_pinned_tree_wins_and_reuses_tabs() {
        let mut s = state();
        let a = s.add_tab(0, "https://a", false);
        s.pin(a);
        s.track_changes(); // baseline: never edited locally
        assert_eq!(s.spaces[0].pinned_modified, 0);
        // An untouched remote (modified 0) never overrides.
        assert!(s.apply_remote(&[device(vec![synced("A", &[], 0)])]).is_empty());
        assert_eq!(s.order(0, false), vec![a]);
        // A newer remote edit replaces the tree, keeping the existing tab for a URL it still has.
        s.apply_remote(&[device(vec![synced("A", &["https://b", "https://a"], 50), synced("New", &["https://c"], 40)])]);
        let order = s.order(0, false);
        assert_eq!(order.len(), 2);
        assert_eq!(order[1], a);
        assert_eq!(s.spaces[0].pinned_modified, 50);
        assert_eq!(s.space_index("New").map(|i| s.order(i, false).len()), Some(1));
        // Browsing inside a pinned tab is not an edit; unpinning is.
        s.tabs.get_mut(&a).unwrap().url = "https://a/deep/page".into();
        assert!(!s.track_changes());
        s.unpin(a);
        assert!(s.track_changes());
        assert!(s.spaces[0].pinned_modified > 50);
    }

    #[test]
    fn pin_moves_between_sections_and_folders_flatten() {
        let mut s = state();
        let a = s.add_tab(0, "https://a", false);
        s.pin(a);
        assert!(s.is_pinned(a) && s.spaces[0].today.is_empty());
        let f = s.new_id();
        s.spaces[0].pinned.push(Node::Folder { id: f, name: "F".into(), open: false, children: vec![] });
        s.detach(a);
        if let Some(Node::Folder { children, .. }) = find_folder(&mut s.spaces[0].pinned, f) {
            children.push(Node::Tab { id: a });
        }
        assert_eq!(s.order(0, true), Vec::<TabId>::new());
        assert_eq!(s.order(0, false), vec![a]);
        s.delete_folder(f);
        assert_eq!(s.order(0, true), vec![a]);
    }

    #[test]
    fn folders_holding_lists_enclosing_folders_outermost_first() {
        let inner = Node::Folder { id: 2, name: "In".into(), open: true, children: vec![Node::Tab { id: 3 }] };
        let nodes = vec![Node::Tab { id: 9 }, Node::Folder { id: 1, name: "Out".into(), open: true, children: vec![Node::Tab { id: 4 }, inner] }];
        assert_eq!(folders_holding(&nodes, 3), vec![1, 2]);
        assert_eq!(folders_holding(&nodes, 4), vec![1]);
        assert!(folders_holding(&nodes, 9).is_empty());
    }

    #[test]
    fn move_items_keeps_order_and_folders_carry_their_tabs() {
        let mut s = state();
        let [a, b, c, d] = ["a", "b", "c", "d"].map(|u| s.add_tab(0, &format!("https://{u}"), false));
        let f = s.new_id();
        s.spaces[0].kept.push(Node::Folder { id: f, name: "F".into(), open: true, children: vec![Node::Tab { id: d }] });
        s.spaces[0].today.retain(|t| *t != d);
        // c, the folder and d (inside it, so it stays there) go to the pinned list, in that order.
        let moved = s.move_items(&[c, f, d], 0, None, Some("pinned"), false, None);
        assert_eq!(moved.iter().map(|m| m.0).collect::<Vec<_>>(), vec![c, d]);
        assert_eq!(s.spaces[0].pinned.iter().map(node_id).collect::<Vec<_>>(), vec![c, f]);
        assert!(s.spaces[0].kept.is_empty() && s.section_of(d) == Some("pinned"));
        // Dropped above a (index 0 of today): b and c land there, before a; a folder can't go to today.
        s.move_items(&[f, b, c], 0, None, Some("today"), false, Some(0));
        assert_eq!(s.spaces[0].today, vec![b, c, a]);
        assert_eq!(s.spaces[0].pinned.iter().map(node_id).collect::<Vec<_>>(), vec![f]);
        // Dropped just below b (index 1, which is c, itself moving): before a.
        s.move_items(&[a, c], 0, None, Some("today"), false, Some(1));
        assert_eq!(s.spaces[0].today, vec![b, a, c]);
        // Into the folder, but not the folder into itself.
        s.move_items(&[f, a], 0, Some(f), None, false, None);
        assert_eq!(flat_ids(&s.spaces[0].pinned), vec![d, a]);
    }

    #[test]
    fn split_groups_sit_together_and_survive_moves() {
        let mut s = state();
        let [a, b, c] = ["a", "b", "c"].map(|u| s.add_tab(0, &format!("https://{u}"), false));
        s.pin(a);
        // Dropping c on pinned a: c joins a's split and sits after it in the pinned list.
        assert!(s.join_split(a, c, 4));
        assert_eq!(s.spaces[0].splits, vec![vec![a, c]]);
        assert_eq!(s.spaces[0].pinned.iter().map(node_id).collect::<Vec<_>>(), vec![a, c]);
        assert_eq!(s.spaces[0].today, vec![b]);
        // Moving the group to today keeps it a group.
        s.move_items(&[a, c], 0, None, Some("today"), false, Some(0));
        s.tidy_splits();
        assert_eq!(s.spaces[0].splits, vec![vec![a, c]]);
        assert!(!s.join_split(a, b, 2));
        // Closing one leaves a group of one, which goes.
        s.close_tab(c, |_| true);
        s.tidy_splits();
        assert!(s.spaces[0].splits.is_empty());
    }

    #[test]
    fn old_single_split_is_read_into_groups() {
        let mut s = state();
        let [a, b] = ["a", "b"].map(|u| s.add_tab(0, &format!("https://{u}"), false));
        s.spaces[0].split = vec![a, b];
        s.tidy_splits();
        assert_eq!(s.spaces[0].splits, vec![vec![a, b]]);
        assert!(s.spaces[0].split.is_empty());
    }
    #[test]
    fn older_pages_by_words_in_any_order() {
        let mut s = State::default();
        for (i, (title, url, visits)) in [("New Notes", "https://a.com/notes", 9), ("Rust Notes", "https://b.com/x", 1), ("Notes", "https://rust.com", 5), ("Other", "https://c.com", 7)].into_iter().enumerate() {
            s.history.push(HistoryEntry { url: url.into(), title: title.into(), visits, last: 100 - i as u64 });
        }
        let urls = |q: &str| s.older_pages(q, 1, 0).iter().map(|r| r["url"].as_str().unwrap().to_string()).collect::<Vec<_>>();
        assert_eq!(urls("NOTES rust"), ["https://rust.com", "https://b.com/x"]);
        assert_eq!(urls("notes"), ["https://rust.com", "https://b.com/x"]);
        assert!(urls(" ").is_empty() && urls("nothing here").is_empty());
    }

    #[test]
    fn history_keeps_no_sign_in_codes() {
        for (went, kept) in [
            ("https://a.com/cb?code=SECRET&state=1#access_token=T", "https://a.com/cb"),
            ("https://a.com/cb?next=home&code=S&state=2", "https://a.com/cb?next=home"),
            ("https://a.com/#id_token=x&page=3", "https://a.com/#page=3"),
            ("https://a.com/product?code=123", "https://a.com/product?code=123"),
            ("https://a.com/search?q=state+code#top", "https://a.com/search?q=state+code#top"),
        ] {
            assert_eq!(super::without_codes(went), kept);
        }
        let mut s = State::default();
        s.record_visit("https://a.com/cb?code=SECRET&state=1", "");
        s.update_history_title("https://a.com/cb?code=SECRET&state=1", "Signed in");
        assert_eq!((s.history[0].url.as_str(), s.history[0].title.as_str()), ("https://a.com/cb", "Signed in"));
    }

    #[test]
    fn importing_twice_adds_nothing_twice() {
        let tab = |u: &str| ImportedTab { title: u.into(), url: u.into() };
        let imp = |extra: bool| {
            let mut pinned = vec![ImportedNode::Tab(tab("https://a.com")), ImportedNode::Folder { title: "F".into(), children: vec![ImportedNode::Tab(tab("https://b.com"))] }];
            if extra {
                pinned.push(ImportedNode::Tab(tab("https://new.com")));
            }
            Imported { spaces: vec![crate::import::ImportedSpace { title: "Work".into(), pinned, tabs: vec![tab("https://c.com")] }], ..Default::default() }
        };
        let mut s = State::default();
        s.apply_import("Arc", imp(false));
        let i = s.space_index("Work").unwrap();
        assert_eq!((s.tabs.len(), s.spaces[i].pinned.len()), (3, 2));
        s.apply_import("Arc", imp(true));
        assert_eq!((s.tabs.len(), s.spaces[i].pinned.len(), s.spaces[i].today.len()), (4, 3, 1));
    }

    /// Configured spaces follow config order; one made in the app stays after the space it followed.
    #[test]
    fn reconcile_keeps_runtime_spaces_where_they_were_put() {
        let mut cfg = Config::defaults();
        let sc = |n: &str| crate::config::SpaceConfig { name: n.into(), profile: None, theme: None, icon: None, folder: None, settings: None };
        cfg.spaces = vec![sc("A"), sc("B"), sc("C")];
        let mut s = State::default();
        for n in ["New", "A", "B", "Mine", "C"] {
            s.spaces.push(Space { name: n.into(), ..Default::default() });
        }
        s.active_space = 3;
        s.reconcile_spaces(&cfg);
        let names = |s: &State| s.spaces.iter().map(|x| x.name.clone()).collect::<Vec<_>>();
        assert_eq!(names(&s), ["New", "A", "B", "Mine", "C"]);
        assert_eq!(s.active_space, 3);
        cfg.spaces = vec![sc("C"), sc("A"), sc("B")];
        s.reconcile_spaces(&cfg);
        assert_eq!(names(&s), ["New", "C", "A", "B", "Mine"]);
        assert_eq!(s.spaces[s.active_space].name, "Mine");
    }
}
