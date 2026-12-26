use crate::command::Command;
use anyhow::{Context, Result};
use serde::{Deserialize, Serialize};
use serde_yaml::Value;
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

pub const DEFAULT_YAML: &str = include_str!("../config/default.yaml");
pub const STARTER_YAML: &str = include_str!("../config/starter.yaml");

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Config {
    pub search_engine: String,
    pub editor: String,
    pub terminal: String,
    pub new_tab_url: String,
    pub user_agent: String,
    pub layout: Layout,
    pub sidebar: SidebarConfig,
    pub start_page: String,
    pub start_background: String,
    pub liquid_glass: bool,
    pub escape_hints: bool,
    pub welcome: bool,
    pub welcome_permissions: bool,
    pub welcome_agent_setup: bool,
    pub welcome_space_colors: bool,
    pub command_bar: CommandBarConfig,
    pub site_search: BTreeMap<String, Option<SiteSearch>>,
    /// Your own bangs, over the built-in ones: a name and an address with `%s`. None turns one off.
    pub bangs: BTreeMap<String, Option<String>>,
    pub find: FindConfig,
    pub links: LinksConfig,
    pub tabs: TabsConfig,
    pub window: WindowConfig,
    pub peek: PeekConfig,
    pub history: HistoryConfig,
    pub import: ImportConfig,
    pub downloads: DownloadsConfig,
    pub toast_seconds: f64,
    pub toast_seconds_long: f64,
    #[serde(default)]
    pub animations: Animations,
    pub reader_view: ReaderConfig,
    pub capture: CaptureConfig,
    pub streaming: StreamingConfig,
    pub privacy: PrivacyConfig,
    pub chats: ChatsConfig,
    pub terminal_panel: TerminalPanelConfig,
    pub ai_actions: BTreeMap<String, Option<AiAction>>,
    pub watch: WatchConfig,
    pub notifications: NotificationsConfig,
    pub tasks: Vec<TaskConfig>,
    /// Older name for tasks that write a page.
    pub briefs: Vec<TaskConfig>,
    pub permissions: PermissionsConfig,
    pub pages: PagesConfig,
    pub translate: TranslateConfig,
    pub little_window: LittleWindowConfig,
    pub profiles: Vec<ProfileConfig>,
    pub spaces: Vec<SpaceConfig>,
    pub routes: Vec<Route>,
    /// Host pattern → profile that site always uses.
    pub site_profiles: BTreeMap<String, Option<String>>,
    pub projects: ProjectsConfig,
    pub remember_account: RememberAccountConfig,
    /// Another browser's shortcuts laid over Valerie's (see `shortcuts_like_keys`).
    pub shortcuts_like: String,
    pub shortcut_list: ShortcutListConfig,
    pub keybindings: BTreeMap<String, Option<Binding>>,
    pub vim: VimConfig,
    pub mcp: McpConfig,
    pub sync: SyncConfig,
    pub mobile: MobileConfig,
    pub updates: UpdatesConfig,
    pub plugin_marketplace: MarketplaceConfig,
    pub triage: TriageConfig,
    pub agents: AgentsConfig,
    pub content_blocking: BlockingConfig,
    pub passwords: PasswordsConfig,
    pub themes: BTreeMap<String, Theme>,
    pub ui: UiConfig,
    pub menu: MenuConfig,
    pub context_menu: ContextMenuConfig,
    pub mouse: MouseConfig,
    pub gestures: GesturesConfig,
    pub app: AppConfig,
    pub global_keybindings: BTreeMap<String, Option<Binding>>,
    pub rules: Vec<NetRule>,
    pub sites: BTreeMap<String, Option<SiteSettings>>,
    pub language: String,
    pub extensions: ExtensionsConfig,
    pub logs: LogsConfig,
    pub change_history: ChangeHistoryConfig,
    pub saved_settings: SavedSettingsConfig,
    pub support_link: SupportLinkConfig,
    pub usage_numbers: UsageNumbersConfig,
    pub whats_new: WhatsNewConfig,
    pub task_manager: TaskManagerConfig,
}

/// Valerie on iPhone and iPad (ios/): the phone reads these from the synced file; here they're only checked.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MobileConfig {
    pub open_in: String,
    pub edge_to_edge: bool,
    pub space: MobileSpaceConfig,
    pub vpn: MobileVpnConfig,
    pub bar: MobileBarConfig,
    pub tab_list_from: String,
    pub pull_down_list: String,
    pub space_swipe: String,
    pub space_swipe_on_folders: bool,
    pub tab_drag_changes_space: bool,
    pub tab_close_buttons: bool,
    pub tab_grid: bool,
    pub keep_forms: bool,
    pub minus_for_saved_tabs: bool,
    pub today_labels: bool,
    pub space_icons: u32,
    pub side_grip: bool,
    pub strip_space_swipe: String,
    pub end_swipe_closes: bool,
    pub private_button: bool,
    pub swipe_closes: bool,
    pub swipe_keeps: bool,
    pub tab_menu_after: f64,
    pub sidebar: String,
    pub sidebar_side: String,
    pub left_handed: bool,
    pub sidebar_corner_radius: f64,
    pub sidebar_space_name: bool,
    pub fill_tile_rows: bool,
    pub sidebar_save_button: bool,
    pub hidden_sidebar_opens: String,
    pub clock_in_sidebar: bool,
    pub unfolded_sideways: String,
    pub unfolded_desktop_sites: bool,
    pub reader_book: bool,
    pub unfolded_blank_swipe: String,
    pub folded_full_screen: bool,
    pub unfolded_full_screen: bool,
    pub clock_glass: String,
    pub clock_hides_for_buttons: bool,
    #[serde(deserialize_with = "link_tap")]
    pub double_tap_link: String,
    #[serde(deserialize_with = "link_tap")]
    pub two_finger_tap_link: String,
    #[serde(deserialize_with = "page_tap")]
    pub double_tap_page: String,
    pub page_swipe: String,
    #[serde(deserialize_with = "page_tap")]
    pub double_tap_controls: String,
    #[serde(deserialize_with = "saved_tab_tap")]
    pub double_tap_saved_tab: String,
    pub double_tap_tab: String,
    pub double_tap_wait: f64,
    pub address_on_saved_tab: String,
    #[serde(deserialize_with = "haptics_level")]
    pub haptics: String,
    pub live_tabs: u32,
    pub downloads: MobileDownloadsConfig,
    pub from_other_devices: bool,
    pub agents_at_work: bool,
    pub search_suggestions: bool,
    pub search: MobileSearchConfig,
    pub setup: MobileSetupConfig,
    pub tour: bool,
    pub first_tour: String,
    pub ask_notifications: bool,
    pub ask_default_browser: bool,
    pub space_colors: bool,
    pub ask_space_colors: bool,
    pub space_editing: bool,
    pub space_lock: bool,
    pub customize: MobileCustomizeConfig,
    pub on_device_ai: MobileOnDeviceAiConfig,
    pub ask_page: bool,
    pub text_size: f64,
    pub page_tools: Vec<String>,
    pub private_tabs: MobilePrivateConfig,
    pub passwords: MobilePasswordsConfig,
    pub ad_blocking_button: bool,
    pub ad_list_downloads: String,
    pub picture_menu: bool,
    pub link_preview: bool,
    pub history_button: bool,
    pub website_link: bool,
    pub tips: MobileTipsConfig,
    pub import_button: bool,
    pub report_button: bool,
    pub icon_choice: bool,
    pub reading_list: bool,
    pub page_windows: bool,
    pub extensions: bool,
    pub handoff: bool,
    pub outside: MobileOutsideConfig,
    pub buttons: Vec<MobileButton>,
    pub gestures: MobileGesturesConfig,
    pub widgets: Vec<MobileWidget>,
    pub scripts: Vec<MobileScript>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MobileCustomizeConfig {
    pub enabled: bool,
    pub hold_menu: bool,
    pub in_tour: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MobileOnDeviceAiConfig {
    pub enabled: bool,
    pub suggestions: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MobileSetupConfig {
    pub clean_page: bool,
    pub bookmarks: bool,
    pub sync: bool,
    pub ends_in_search: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MobileTipsConfig {
    pub enabled: bool,
    pub messages: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MobileOutsideConfig {
    pub shortcuts: bool,
    pub current_page: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MobilePrivateConfig {
    pub lock: bool,
    pub cover: bool,
    pub search_engine: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MobilePasswordsConfig {
    pub fill: bool,
    pub offer_to_save: bool,
    pub face_id: bool,
    pub other_apps: bool,
    pub apple_button: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct MobileButton {
    pub name: String,
    #[serde(default)]
    pub icon: String,
    #[serde(rename = "in", default)]
    pub places: Vec<String>,
    /// A command, one step, or a list of them.
    #[serde(rename = "do")]
    pub run: serde_yaml::Value,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MobileGesturesConfig {
    #[serde(deserialize_with = "gesture")]
    pub shake: String,
    #[serde(deserialize_with = "gesture")]
    pub three_finger_tap: String,
    #[serde(deserialize_with = "gesture")]
    pub three_finger_swipe_up: String,
    #[serde(deserialize_with = "gesture")]
    pub three_finger_swipe_down: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct MobileWidget {
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub text: Option<String>,
    #[serde(default)]
    pub links: Option<Vec<MobileLink>>,
    #[serde(default)]
    pub html: Option<String>,
    #[serde(default = "widget_height")]
    pub height: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct MobileLink {
    pub name: String,
    pub url: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct MobileScript {
    pub name: String,
    pub sites: Vec<String>,
    #[serde(default)]
    pub css: String,
    #[serde(default)]
    pub js: String,
    #[serde(default = "yes")]
    pub enabled: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MobileDownloadsConfig {
    pub folder: String,
    pub menu: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MobileSearchConfig {
    pub field: String,
    pub top_hit: bool,
    pub saved_first: bool,
    pub buttons: bool,
    pub close_button: bool,
    /// A name in `site_search`, or "off".
    #[serde(deserialize_with = "gesture")]
    pub ask_ai: String,
    pub keyboard_on_open: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MobileSpaceConfig {
    pub enabled: bool,
    pub name: String,
    pub icon: String,
    pub theme: ThemeRef,
    /// "same", true or false.
    pub liquid_glass: Value,
    pub position: String,
    pub archive_after_hours: f64,
    pub sites: Vec<String>,
    pub buttons: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MobileVpnConfig {
    pub shortcut_on: String,
    pub shortcut_off: String,
    pub shortcut_when: String,
    pub shortcut_off_after: f64,
    pub shortcut_list: bool,
    pub tailscale: MobileTailscaleConfig,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MobileTailscaleConfig {
    pub connect: String,
    pub sites: Vec<String>,
    pub stay_minutes: f64,
    pub name: String,
    pub control_url: String,
}

impl MobileVpnConfig {
    /// What `valerie check-config` says about it.
    pub fn problems(&self) -> Vec<String> {
        let (mut out, t) = (vec![], &self.tailscale);
        if !self.shortcut_off.is_empty() && self.shortcut_on.is_empty() {
            out.push("mobile: vpn.shortcut_off does nothing without vpn.shortcut_on".into());
        }
        if !["button", "open"].contains(&self.shortcut_when.as_str()) {
            out.push(format!("mobile: vpn.shortcut_when is {:?}; use button or open", self.shortcut_when));
        }
        if !(0.0..=600.0).contains(&self.shortcut_off_after) {
            out.push(format!("mobile: vpn.shortcut_off_after is {}; use seconds from 0 to 600", self.shortcut_off_after));
        }
        if !["links", "open", "off"].contains(&t.connect.as_str()) {
            out.push(format!("mobile: vpn.tailscale.connect is {:?}; use links, open or off", t.connect));
        }
        if !(0.0..=1440.0).contains(&t.stay_minutes) {
            out.push(format!("mobile: vpn.tailscale.stay_minutes is {}; use minutes from 0 to 1440", t.stay_minutes));
        }
        if !t.control_url.is_empty() && !t.control_url.starts_with("http") {
            out.push(format!("mobile: vpn.tailscale.control_url is {:?}; use an address that starts with https://", t.control_url));
        }
        for s in t.sites.iter().filter(|s| s.contains("://") || (s.contains('/') && s.split('/').nth(1).is_none_or(|n| n.parse::<u8>().is_err()))) {
            out.push(format!("mobile: vpn.tailscale.sites has {s:?}; use a name like nas.home or a range like 192.168.1.0/24"));
        }
        out
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MobileBarConfig {
    pub bottom_gap: f64,
    pub position: String,
    pub hide_on_scroll: bool,
    pub strip_search_button: bool,
    pub save_button: bool,
    pub back_button: String,
    pub reload_button: bool,
    pub space_button: bool,
}

/// The Task Manager page: what each tab and Valerie's helper processes cost (`src/task_manager.rs`).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TaskManagerConfig {
    pub refresh_seconds: u32,
    pub sort_by: String,
    pub end_process: bool,
}

/// Named copies of config.yaml to switch between (`src/saved_settings.rs`).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SavedSettingsConfig {
    pub keep_changes: bool,
    pub in_command_bar: bool,
}

/// Opt-in numbers about how many people use Valerie (`src/usage.rs`).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UsageNumbersConfig {
    pub share: String,
    pub ask_at_setup: bool,
}

/// The What's New page (`src/whats_new.rs`).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WhatsNewConfig {
    pub open_after_update: bool,
    pub usage_card: bool,
}

/// The line with a link to chip in, at the bottom of the Saved Settings page (never on the phone: App Review 3.1.1).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SupportLinkConfig {
    pub show: bool,
    pub messages: Vec<String>,
}

/// The history of changes to the settings, plugins and looks (`src/history.rs`).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ChangeHistoryConfig {
    pub enabled: bool,
    pub keep: usize,
}

/// Valerie's log files (what went wrong, for you and your AI to read).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LogsConfig {
    pub keep_days: u64,
    /// errors | events | verbose.
    #[serde(default = "default_log_level")]
    pub level: String,
}

fn default_log_level() -> String {
    "events".into()
}

/// Your own CSS for Valerie's windows (ui/*.css in the config folder).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UiConfig {
    pub custom_css: bool,
}

/// The menu bar.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MenuConfig {
    pub hide: Vec<String>,
    pub rename: BTreeMap<String, Option<String>>,
    pub commands: BTreeMap<String, Option<String>>,
    pub quit_shortcut: String,
    pub confirm_quit: bool,
    /// File, Edit, View, History, Window and Help menus laid out like other browsers; false = the older Tabs / View / Tools menus.
    pub browser_menus: bool,
    /// How many recently visited pages the History menu lists (0 = none).
    pub recent_pages: usize,
    /// A Bookmarks menu listing your favorites and pinned tabs.
    pub bookmarks: bool,
}

/// Valerie's right-click menus.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ContextMenuConfig {
    pub hide: Vec<String>,
    #[serde(default)]
    pub panels: ContextMenuPanels,
}

/// Right-click menus drawn by a plugin's panel instead of the system's; empty = the usual menu.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct ContextMenuPanels {
    pub tab: String,
    pub page: String,
    pub folder: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MouseConfig {
    pub back_button: Option<Binding>,
    pub forward_button: Option<Binding>,
    #[serde(default)]
    pub sidebar_back_button: Option<Binding>,
    #[serde(default)]
    pub sidebar_forward_button: Option<Binding>,
    pub middle_click_tab: Option<Binding>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GesturesConfig {
    pub swipe_to_go_back: bool,
    pub swipe_back_closes_tab: bool,
    pub pinch_to_zoom: bool,
}

/// Valerie outside its window: the Dock and the menu bar.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AppConfig {
    pub icon: String,
    pub icon_choice: bool,
    pub icon_step: bool,
    pub icon_keeps_v: bool,
    pub dock_menu: Vec<Binding>,
    pub menu_bar_icon: String,
    pub menu_bar_menu: Vec<Binding>,
    pub command_line_tool: bool,
    pub keep_running_when_closed: bool,
    pub keep_running_when_closed_without_dock: bool,
    pub unload_when_closed_minutes: f64,
    pub reload_when_reopened: bool,
    pub refresh_graphics: bool,
    pub graphics_buffers_budget: u64,
    pub sleep_tabs_at_buffers: u64,
    pub linux_nvidia_fix: String,
}

/// A network rule: block, redirect, hide or add a header. Exactly one of block / redirect / hide / header.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct NetRule {
    /// Requests to stop: Adblock syntax ("||ads.example.com^") or an address with * wildcards.
    pub block: String,
    /// Pages to send elsewhere (an address with * wildcards) …
    pub redirect: String,
    /// … and where: the address, where each * is what the matching * in `redirect` matched.
    pub to: String,
    /// Elements to hide (a CSS selector).
    pub hide: String,
    /// A request header to add ("Name: value") to pages you open.
    pub header: String,
    /// Which sites it applies to (hosts like "example.com", "*.edu"); empty = every site.
    pub site: String,
}

/// Settings for one site (`sites:`); anything left out follows the global setting.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct SiteSettings {
    pub camera: Option<String>,
    pub microphone: Option<String>,
    pub location: Option<String>,
    pub notifications: Option<String>,
    pub user_agent: Option<String>,
    pub zoom: Option<f64>,
    pub autoplay: Option<bool>,
    pub dark_mode: Option<String>,
    pub vim: Option<bool>,
    pub links: Option<BTreeMap<String, String>>,
    pub unload: Option<bool>,
    pub ad_blocking: Option<bool>,
    pub popups: Option<String>,
    pub block_popups: Option<bool>,
    pub cookie_banners: Option<String>,
    /// f-hint letters for buttons on this site, by what the button says ("Merge": "m").
    pub hints: Option<BTreeMap<String, String>>,
    pub pdf_viewer: Option<bool>,
    pub strict_sites: Option<String>,
    /// allow | muted | block
    pub self_playing_videos: Option<String>,
    pub slow_in_background: Option<bool>,
    /// chromium | webkit
    pub engine: Option<String>,
}

impl SiteSettings {
    /// Fill in what `more` sets (it wins).
    fn overlay(&mut self, more: &SiteSettings) {
        macro_rules! take {
            ($($f:ident),*) => { $( if more.$f.is_some() { self.$f = more.$f.clone(); } )* };
        }
        take!(camera, microphone, location, notifications, user_agent, zoom, autoplay, dark_mode, vim, links, unload, ad_blocking, popups, block_popups, cookie_banners, hints, pdf_viewer, strict_sites, self_playing_videos, slow_in_background, engine);
    }
}

/// The `sites:` settings for an address: every matching entry, the most specific (longest pattern) winning.
pub fn site_settings_for(sites: &BTreeMap<String, Option<SiteSettings>>, url: &str) -> SiteSettings {
    let mut hits: Vec<(&String, &SiteSettings)> = sites
        .iter()
        .filter_map(|(k, v)| v.as_ref().map(|v| (k, v)))
        .filter(|(k, _)| url.starts_with("http") && crate::plugins::matches(&[(*k).clone()], url))
        .collect();
    hits.sort_by_key(|(k, _)| k.len());
    let mut out = SiteSettings::default();
    for (_, s) in hits {
        out.overlay(s);
    }
    out
}

fn default_ext_memory_limit_mb() -> u64 {
    512
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ExtensionsConfig {
    pub enabled: bool,
    pub turned_off: Vec<String>,
    pub folder: String,
    #[serde(default = "yes")]
    pub chrome_web_store: bool,
    #[serde(default = "yes")]
    pub offer_from_apps: bool,
    #[serde(default = "yes")]
    pub in_command_bar: bool,
    #[serde(default)]
    pub switches_in_command_bar: bool,
    #[serde(default = "yes")]
    pub web_inspector: bool,
    #[serde(default = "yes")]
    pub native_apps: bool,
    #[serde(default = "yes")]
    pub log_page_problems: bool,
    #[serde(default)]
    pub logins_from: String,
    #[serde(default = "default_ext_memory_limit_mb")]
    pub memory_limit_mb: u64,
    #[serde(default = "yes")]
    pub in_chromium: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Layout {
    pub arrangement: String,
    pub tab_bar: TabBar,
    pub sidebar_visible: bool,
    pub sidebar_width: f64,
    pub sidebar_size: String,
    pub sidebar_position: SidebarPosition,
    pub reveal_sidebar_on_edge: bool,
    pub reveal_sidebar_over_page: bool,
    pub bezel: f64,
    pub corner_radius: f64,
    pub split_gap: f64,
    pub split_focus: String,
    pub pinned_style: String,
    pub animation_ms: f64,
    pub top_bar_height: f64,
    pub font: String,
    pub split_max_panes: usize,
    pub split_unfocused_opacity: f64,
    pub split_border_width: f64,
    pub split_resize: bool,
    pub split_copies_pinned: bool,
    pub split_grab_width: f64,
    pub split_grab_height: f64,
}

/// Which bits of sidebar text and chrome are shown.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SidebarConfig {
    pub nav_buttons: bool,
    #[serde(default = "yes")]
    pub extensions_button: bool,
    pub history_menu: bool,
    pub url_bar: bool,
    pub url_path: bool,
    pub url_lock_icon: bool,
    pub space_name: bool,
    pub favorites: bool,
    pub pinned_hint: bool,
    pub pinned_stay_on_top: bool,
    pub compact_pinned: String,
    pub pinned_folder_icon: String,
    pub kept_section: bool,
    pub name_new_folders: bool,
    pub minus_for_saved_tabs: bool,
    pub double_click_closes_saved_tabs: bool,
    pub remove_closed_saved_tabs: bool,
    pub folder_minus: bool,
    pub close_folder_with_last_tab: bool,
    pub open_folder_of_active_tab: bool,
    pub folded_folders_show_open_tabs: bool,
    pub closed_tab_goes_home: bool,
    pub folder_animation: String,
    pub folder_animation_ms: f64,
    pub new_tab_button: bool,
    pub space_chats: bool,
    pub needs_you: bool,
    #[serde(default = "yes")]
    pub agents_at_work: bool,
    #[serde(default = "yes")]
    pub agent_tab_mark: bool,
    pub folder_style: String,
    pub folder_preview: bool,
    pub folder_arrow: bool,
    pub today_label: bool,
    pub clear_button: String,
    pub space_switcher: bool,
    pub order: Vec<String>,
    pub tab_height: f64,
    pub now_playing: bool,
    pub now_playing_skip: f64,
    pub compact_width: f64,
    pub medium_width: f64,
    pub medium_tab_text: String,
    /// "branch" | "folder" | "none"
    pub local_site_label: String,
    pub max_width: f64,
    pub pinned_columns: u32,
    pub pinned_tile_height: f64,
    pub swipe_between_spaces: bool,
    pub drag_between_spaces: bool,
    pub swipe_distance: f64,
    pub swipe_settle_ms: f64,
    pub preload_on_hover: bool,
    pub preload_delay_ms: f64,
    pub preload_at_most: f64,
    pub tab_preview: bool,
    pub tab_preview_delay_ms: f64,
    pub tab_preview_picture: bool,
    pub tab_preview_current: bool,
    pub tab_numbers: bool,
    pub tab_numbers_delay_ms: u64,
    pub double_click_edge: bool,
    pub multi_select: bool,
    pub copy_picked_links: bool,
    pub click_away_clears_picked: bool,
    pub drop_to_split: bool,
    pub alt_click_to_split: bool,
    pub drag_folders: bool,
    pub drag_to_edge_switches_space: bool,
    pub drag_to_edge_ms: f64,
    pub reorder_spaces: bool,
    pub split_rows: bool,
    /// "each" | "one"
    pub split_row_buttons: String,
    /// "hover" | "always" | "never" (true and false from older settings files mean always and never).
    #[serde(deserialize_with = "title_scroll_mode")]
    pub scroll_long_titles: String,
    pub title_scroll_speed: f64,
    pub title_scroll_style: String,
}

/// What modified clicks on links do; values are link actions (see config/default.yaml).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LinksConfig {
    pub middle_click: String,
    pub cmd_click: String,
    pub shift_click: String,
    pub option_click: String,
    pub cmd_shift_click: String,
    pub option_shift_click: String,
    pub context_menu: bool,
    pub show_url_on_hover: bool,
    pub popups: String,
    pub popup_look: String,
    /// Sign-in and blank pop-ups that ask for no size open as linked windows too.
    #[serde(default = "yes")]
    pub sign_in_windows: bool,
    pub block_popups: bool,
    pub app_schemes: Vec<String>,
    #[serde(default)]
    pub apps_from_background_tabs: bool,
    pub open_below_current_tab: bool,
    /// Links from other apps go to the tab that shows their page already.
    #[serde(default)]
    pub switch_to_open_tab: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FindConfig {
    pub minimap: bool,
    pub highlight_all: bool,
    pub highlight_color: String,
    pub current_color: String,
    pub match_case: bool,
    pub whole_words: bool,
    pub option_buttons: bool,
    pub close_button: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SiteSearch {
    pub keywords: Vec<String>,
    /// Search URL with `%s` where the query goes.
    pub url: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CommandBarConfig {
    #[serde(default)]
    pub hide_commands: Vec<String>,
    pub site_search: bool,
    pub bangs: bool,
    pub footer_hints: bool,
    pub empty_hint: bool,
    pub calculator: bool,
    pub top_result: String,
    pub ask_agent_words: usize,
    pub ask_agent_starts: Vec<String>,
    pub customize_row: bool,
    #[serde(default = "yes")]
    pub exact_command_first: bool,
    pub shift_enter_to_chats: bool,
    #[serde(default = "yes")]
    pub cmd_enter_keeps_browsing: bool,
    #[serde(default = "yes")]
    pub cmd_shift_enter_goes_to_chat: bool,
    pub send_to_chats_tip: bool,
    #[serde(default = "yes")]
    pub over_other_apps: bool,
    pub width: f64,
    pub top: f64,
    pub font_size: f64,
    pub max_results: usize,
    pub dim_background: f64,
    pub result_weights: BTreeMap<String, f64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TabBar {
    Side,
    Top,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SidebarPosition {
    Left,
    Right,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TabsConfig {
    pub archive_after_hours: f64,
    pub ask_to_keep_unused_days: f64,
    #[serde(default)]
    pub snooze: Vec<String>,
    pub unload_after_minutes: f64,
    pub unload_while_window_open: bool,
    #[serde(default = "yes")]
    pub keep_unfinished: bool,
    #[serde(default = "yes")]
    pub keep_back_history: bool,
    pub new_tab_position: String,
    pub autoplay_in_background: bool,
    pub play_when_shown: bool,
    pub picture_in_picture_on_leave: bool,
    pub live_icons: bool,
    pub undo_close: bool,
    #[serde(default)]
    pub hold_to_close: bool,
    pub close_window_when_empty: bool,
    pub after_close: String,
    pub next_tab: String,
    pub zoom: String,
    pub default_zoom: f64,
    pub zoom_step: f64,
    pub zoom_min: f64,
    pub zoom_max: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ReaderConfig {
    pub theme: String,
    pub font: String,
    pub font_size: f64,
    pub width: f64,
    pub line_height: f64,
}

/// One agent: a CLI Valerie knows (claude, codex, opencode, pi, cursor, hermes) and the model to ask for, or any
/// command that takes a prompt and prints an answer.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct AgentDef {
    pub cli: String,
    pub model: String,
    pub command: Vec<String>,
}

/// A one-click job for an agent (`ai_actions`).
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct AiAction {
    /// "page": answered under the find bar from the page alone (no tools). "chat": opens in Chats and can use the browser.
    pub mode: String,
    pub prompt: String,
    /// Which agent (a name under agents.available); empty = the one for that mode's job.
    pub agent: String,
}

/// Something an agent does for the user (`tasks`): a morning brief, joining meetings, opening pages, watching a feed…
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct TaskConfig {
    pub name: String,
    /// What to do, in the user's own words.
    pub want: String,
    /// When, in plain words: "every day at 8am", "weekdays at 9", "mondays at 5pm", "every 5 minutes",
    /// "when Valerie starts", "only when I ask".
    pub when: String,
    /// Where the result goes: "page" (a tab with the latest result) | "chat" (a chat with each run) | "notify".
    pub result: String,
    pub space: String,
    /// Which agent; empty = agents.use.tasks.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub agent: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub model: String,
    /// Only this machine runs it (so synced machines don't each run it); empty = any.
    pub machine: String,
    #[serde(skip_serializing_if = "is_true")]
    pub enabled: bool,
    /// Older brief fields: a time and days instead of `when`.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub at: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub days: String,
}

impl Default for TaskConfig {
    fn default() -> Self {
        TaskConfig {
            name: String::new(),
            want: String::new(),
            when: String::new(),
            result: String::new(),
            space: String::new(),
            agent: String::new(),
            model: String::new(),
            machine: String::new(),
            enabled: true,
            at: String::new(),
            days: String::new(),
        }
    }
}

fn is_true(b: &bool) -> bool {
    *b
}

/// When a task runs.
#[derive(Debug, Clone, PartialEq)]
pub enum When {
    /// Once a day at "HH:MM" on the given days ("every day" | "weekdays" | "weekends" | "mon, wed, fri").
    Daily { at: String, days: String },
    Every(u64),
    OnStart,
    Manual,
}

impl When {
    pub fn runs_on(days: &str, weekday: &str) -> bool {
        let d = weekday.to_lowercase();
        let d = &d[..d.len().min(3)];
        match days.trim().to_lowercase().as_str() {
            "" | "every day" | "daily" => true,
            "weekdays" => !matches!(d, "sat" | "sun"),
            "weekends" => matches!(d, "sat" | "sun"),
            list => list.split([',', ' ']).any(|x| x.trim().starts_with(d)),
        }
    }

    /// Plain words for showing to people.
    pub fn describe(&self) -> String {
        match self {
            When::Daily { at, days } => format!("{} at {at}", if days.is_empty() { "every day" } else { days }),
            When::Every(s) if s % 3600 == 0 => format!("every {} hour{}", s / 3600, if *s == 3600 { "" } else { "s" }),
            When::Every(s) => format!("every {} minute{}", s / 60, if *s == 60 { "" } else { "s" }),
            When::OnStart => "when Valerie starts".into(),
            When::Manual => "only when asked".into(),
        }
    }
}

/// Read a schedule written in plain words. None when it can't be understood.
pub fn parse_when(s: &str) -> Option<When> {
    let t = s.trim().to_lowercase().replace(" am", "am").replace(" pm", "pm").replace(" o'clock", "");
    if t.is_empty() || ["manual", "never", "on demand"].contains(&t.as_str()) || t.contains("when i ask") || t.contains("only when") {
        return Some(When::Manual);
    }
    if t.contains("start") || t.contains("launch") || t.contains("when valerie opens") || t.contains("on open") {
        return Some(When::OnStart);
    }
    let words: Vec<&str> = t.split([' ', ',']).filter(|w| !w.is_empty()).collect();
    if t == "hourly" {
        return Some(When::Every(3600));
    }
    if let Some(i) = words.iter().position(|w| *w == "every") {
        let unit = |u: &str| -> Option<u64> {
            match u.trim_end_matches('s') {
                "m" | "min" | "minute" => Some(60),
                "h" | "hr" | "hour" => Some(3600),
                _ => None,
            }
        };
        let (n, u) = match (words.get(i + 1), words.get(i + 2)) {
            (Some(a), _) if a.ends_with(['m', 'h']) && a[..a.len() - 1].parse::<u64>().is_ok() => (a[..a.len() - 1].parse().ok(), unit(&a[a.len() - 1..])),
            (Some(a), Some(b)) if a.parse::<u64>().is_ok() => (a.parse().ok(), unit(b)),
            (Some(a), _) => (Some(1), unit(a)),
            _ => (None, None),
        };
        if let (Some(n), Some(u)) = (n, u) {
            return (n > 0).then_some(When::Every(n * u));
        }
    }
    let at = words.iter().filter(|w| **w != "at").find_map(|w| {
        let looks = w.contains(':') || w.ends_with("am") || w.ends_with("pm") || w.parse::<u32>().is_ok_and(|n| n < 24);
        looks.then(|| parse_time(w)).flatten()
    })?;
    let names = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"];
    let days = if t.contains("weekday") {
        "weekdays".to_string()
    } else if t.contains("weekend") {
        "weekends".to_string()
    } else {
        let picked: Vec<&str> = names.iter().copied().filter(|d| words.iter().any(|w| w.starts_with(d))).collect();
        if picked.is_empty() { "every day".to_string() } else { picked.join(", ") }
    };
    Some(When::Daily { at, days })
}

impl TaskConfig {
    pub fn slug(&self) -> String {
        let s: String = self.name.to_lowercase().chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '-' }).collect();
        s.split('-').filter(|p| !p.is_empty()).collect::<Vec<_>>().join("-")
    }

    pub fn schedule(&self) -> Option<When> {
        if self.when.trim().is_empty() && !self.at.is_empty() {
            return parse_time(&self.at).map(|at| When::Daily { at, days: if self.days.is_empty() { "every day".into() } else { self.days.clone() } });
        }
        parse_when(&self.when)
    }

    /// "page" | "chat" | "notify" (a missing one is a page, like the briefs tasks grew out of).
    pub fn result(&self) -> &str {
        match self.result.as_str() {
            "chat" | "notify" => &self.result,
            _ => "page",
        }
    }
}

/// "8", "8:30", "8am", "5:15pm", "17:00" → "08:00"-style 24-hour time.
pub fn parse_time(s: &str) -> Option<String> {
    let t = s.trim().to_lowercase().replace(' ', "");
    let (t, pm, am) = match (t.strip_suffix("pm"), t.strip_suffix("am")) {
        (Some(x), _) => (x.to_string(), true, false),
        (_, Some(x)) => (x.to_string(), false, true),
        _ => (t.clone(), false, false),
    };
    let (h, m) = t.split_once(':').map_or((t.as_str(), "0"), |(h, m)| (h, m));
    let (mut h, m): (u32, u32) = (h.parse().ok()?, m.parse().ok()?);
    if pm && h < 12 {
        h += 12;
    }
    if am && h == 12 {
        h = 0;
    }
    (h < 24 && m < 60).then(|| format!("{h:02}:{m:02}"))
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct NotificationsConfig {
    pub from_valerie: bool,
    pub websites: String,
    pub sites: BTreeMap<String, String>,
    pub sound: bool,
    #[serde(default)]
    pub sound_file: String,
}

/// Streaming mode: what it covers, and the apps that turn it on while they run.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct StreamingConfig {
    pub on_with: Vec<String>,
    pub hide: Vec<String>,
    pub words: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WatchConfig {
    pub every_minutes: f64,
    pub notify: bool,
    /// Ask the agent only when the watched part of the page (or a search's results) changed since the last check.
    #[serde(default = "yes")]
    pub only_when_changed: bool,
    /// Agents can add, list and stop watches (the watch tool).
    #[serde(default = "yes")]
    pub agents: bool,
}

/// Which agent (by name) does each job; empty = agents.default.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct AgentUse {
    pub chat: String,
    pub find: String,
    pub tasks: String,
    pub customize: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ChatsConfig {
    pub enabled: bool,
    pub theme: String,
    pub access: String,
    pub effort: String,
    pub own_tools: bool,
    pub auto_close_days: f64,
    pub plan_button: bool,
    pub composer_hint: bool,
    pub project_hints: bool,
    pub sync: bool,
    pub ask_in_find: bool,
    pub find_answer_notification: bool,
    pub find_question_words: usize,
    pub ask_when_no_results: usize,
    pub find_ask_shortcut: bool,
    pub page_text_limit: usize,
    pub browser_context: bool,
    pub suggestions: Vec<String>,
    pub snooze: Vec<String>,
    pub projects: Vec<String>,
    pub group_by_project: bool,
    pub steps: String,
    pub usage: bool,
    pub changes: bool,
    pub change_actions: BTreeMap<String, Option<String>>,
    pub worktrees: String,
    pub worktree_folder: String,
    pub worktree_copy: Vec<String>,
    pub closed_list: bool,
    pub close_key_closes_chat: bool,
    pub from_space: String,
    pub agent_menu: String,
    pub search: bool,
    pub app_buttons: bool,
    pub show: Vec<String>,
    pub other_apps: OtherAppsConfig,
    pub t3_button: bool,
}

/// Chats from the other AI apps on this computer (chats.other_apps).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OtherAppsConfig {
    pub enabled: bool,
    pub apps: Vec<String>,
    pub recent: usize,
    pub close_button: bool,
    pub come_back: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TerminalPanelConfig {
    pub enabled: bool,
    pub shell: String,
    pub folder: String,
    pub height: f64,
    pub font: String,
    pub font_size: f64,
    pub line_height: f64,
    pub cursor: String,
    pub cursor_blink: bool,
    pub scrollback: u32,
    pub copy_on_select: bool,
    pub follow_chat: bool,
    pub ask_agent_button: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct WindowConfig {
    pub remember: bool,
    pub reopen_after_crash: bool,
    #[serde(default = "yes")]
    pub page_title: bool,
    pub width: f64,
    pub height: f64,
    pub screen_fraction: f64,
    pub min_width: f64,
    pub min_height: f64,
    pub always_on_top: bool,
    pub opacity: f64,
    pub vibrancy: String,
    pub traffic_lights: String,
}

/// The small animations (`animations:`), one switch each; `layout.animation_ms: 0` turns them all off.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct Animations {
    pub tabs: bool,
    pub press: bool,
    pub nav_buttons: bool,
    pub sound_bars: bool,
    pub mini_player: bool,
    pub space_highlight: bool,
    pub pinned_popup: bool,
    pub start_logo: bool,
    pub command_bar: bool,
    pub command_bar_selection: bool,
    pub command_bar_height: bool,
    pub chat_messages: bool,
    pub chat_steps: bool,
    pub chat_controls: bool,
    pub find_bar: bool,
    pub page_messages: bool,
    pub link_address: bool,
    pub keyboard_click: bool,
    pub plugins_window: bool,
    pub plugins_window_arrival: bool,
    pub built_in_pages: bool,
    pub tab_preview: bool,
}

impl Default for Animations {
    fn default() -> Self {
        Animations { tabs: true, press: true, nav_buttons: true, sound_bars: true, mini_player: true, space_highlight: true, pinned_popup: true, start_logo: true, command_bar: true, command_bar_selection: true, command_bar_height: true, chat_messages: true, chat_steps: true, chat_controls: true, find_bar: true, page_messages: true, link_address: true, keyboard_click: true, plugins_window: true, plugins_window_arrival: false, built_in_pages: true, tab_preview: true }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PeekConfig {
    pub margin: f64,
    pub dim: f64,
    pub corner_radius: f64,
    pub stays_with_tab: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HistoryConfig {
    pub max_pages: usize,
    pub max_archived_tabs: usize,
    pub max_closed_tabs: usize,
    #[serde(default = "yes")]
    pub reopen_together: bool,
    #[serde(default = "yes")]
    pub hide_sign_in_codes: bool,
    #[serde(default = "yes")]
    pub import: bool,
    #[serde(default)]
    pub page: HistoryPage,
}

/// Moving over from another browser (`src/moving_ui.rs`).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ImportConfig {
    pub passwords: bool,
    pub sign_ins: bool,
    pub open_tabs: bool,
    pub agent_help: bool,
}

/// The History page (valerie://page/history).
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct HistoryPage {
    /// day | site | none
    pub group_by: String,
    pub site_icons: bool,
    pub show_visits: bool,
    pub show_address: bool,
}

impl Default for HistoryPage {
    fn default() -> Self {
        HistoryPage { group_by: "day".into(), site_icons: true, show_visits: true, show_address: true }
    }
}

/// The Downloads page (valerie://page/downloads).
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct DownloadsPage {
    /// day | site | type | none
    pub group_by: String,
    pub show_site: bool,
    /// file | folder
    pub click_opens: String,
}

impl Default for DownloadsPage {
    fn default() -> Self {
        DownloadsPage { group_by: "day".into(), show_site: true, click_opens: "file".into() }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DownloadsConfig {
    pub folder: String,
    pub keep_in_list: usize,
    pub ask: bool,
    pub open_when_done: bool,
    #[serde(default = "yes")]
    pub close_empty_tabs: bool,
    #[serde(default = "yes")]
    pub ask_before_quit: bool,
    pub rules: Vec<DownloadRule>,
    #[serde(default)]
    pub page: DownloadsPage,
}

/// Where files of a kind (or from a site) go.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct DownloadRule {
    /// File names to match, e.g. "*.pdf" or "*.{jpg,png}"; empty = any.
    #[serde(rename = "match")]
    pub pattern: String,
    /// Sites it came from (hosts); empty = any.
    pub site: String,
    /// Folder to save into (~ allowed); empty = the usual folder.
    pub folder: String,
    pub open: Option<bool>,
    pub ask: Option<bool>,
}

/// default.yaml, parsed once: it's large, and every config read and settings change starts from it.
fn default_value() -> &'static Value {
    static PARSED: std::sync::OnceLock<Value> = std::sync::OnceLock::new();
    PARSED.get_or_init(|| serde_yaml::from_str(DEFAULT_YAML).expect("default config is valid"))
}

impl Config {
    /// Every task: `tasks`, plus the older `briefs` (pages) and `agents.jobs` (results as notifications).
    pub fn all_tasks(&self) -> Vec<TaskConfig> {
        let mut all: Vec<TaskConfig> = self.tasks.iter().filter(|t| t.enabled).cloned().collect();
        all.extend(self.briefs.iter().filter(|t| t.enabled).cloned());
        for j in self.agents.jobs.iter().filter(|j| j.enabled) {
            let when = match (&j.at, &j.every) {
                (Some(at), _) => format!("every day at {at}"),
                (None, Some(every)) if every.ends_with('d') => "every day at 09:00".into(),
                (None, Some(every)) => format!("every {every}"),
                (None, None) => "only when I ask".into(),
            };
            all.push(TaskConfig {
                name: j.name.clone(),
                want: j.prompt.clone(),
                when,
                result: "notify".into(),
                agent: j.agent.clone().unwrap_or_default(),
                model: j.model.clone().unwrap_or_default(),
                ..Default::default()
            });
        }
        all
    }

    /// The agent for a job ("chat", "find", "tasks", "customize"): its name and definition. A name that isn't under
    /// agents.available but is a known CLI (e.g. "codex") means that CLI with the default model.
    pub fn agent_for(&self, job: &str) -> (String, AgentDef) {
        let u = &self.agents.use_for;
        let pick = match job {
            "chat" => &u.chat,
            "find" => &u.find,
            "tasks" => &u.tasks,
            "customize" => &u.customize,
            _ => &self.agents.default,
        };
        let name = if pick.is_empty() { self.agents.default.clone() } else { pick.clone() };
        self.agent_named(&name)
    }

    /// The user's own instructions for agents doing `job` (chat, find, tasks, customize), ready to go after Valerie's
    /// own rules; empty when they have none.
    pub fn extra_instructions(&self, job: &str) -> String {
        let mine: Vec<&str> = [self.agents.instructions.as_str(), self.agents.instructions_for.get(job).map(String::as_str).unwrap_or("")]
            .into_iter()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .collect();
        if mine.is_empty() {
            return String::new();
        }
        format!("\n\nThe user's own instructions for you (follow them unless they conflict with the rules above):\n{}", mine.join("\n"))
    }

    pub fn agent_named(&self, name: &str) -> (String, AgentDef) {
        let def = self.agent_def(name);
        if self.agents.fallback && def.command.is_empty() && crate::ai::kind(&def.cli).is_some() && !installed(&def.cli) {
            if let Some(k) = crate::ai::KINDS.iter().find(|k| installed(k.id)) {
                // Another machine's choice: use what this one has (its own model, not the other CLI's).
                let mut sub = self.agent_def(k.id);
                if self.agents.available.get(k.id).cloned().flatten().is_none_or(|d| d.model.is_empty()) {
                    sub.model.clear();
                }
                note_fallback(&def.cli, k.id);
                return (k.id.to_string(), sub);
            }
        }
        (name.to_string(), def)
    }

    fn agent_def(&self, name: &str) -> AgentDef {
        let mut def = self.agents.available.get(name).cloned().flatten().unwrap_or_else(|| AgentDef { cli: name.to_string(), ..Default::default() });
        if def.cli.is_empty() && def.command.is_empty() {
            def.cli = name.to_string();
        }
        if def.model.is_empty() {
            def.model = self.agents.model.clone();
        }
        def
    }
}

impl DownloadsConfig {
    /// Where downloads and captures go: `folder` (~ allowed), else the system Downloads folder.
    pub fn dir(&self) -> PathBuf {
        let f = self.folder.trim();
        if f.is_empty() {
            return dirs::download_dir().unwrap_or_else(|| dirs::home_dir().unwrap_or_default());
        }
        match f.strip_prefix("~/") {
            Some(rest) => dirs::home_dir().unwrap_or_default().join(rest),
            None => PathBuf::from(f),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PrivacyConfig {
    pub strip_tracking: bool,
    pub tracking_params: Vec<String>,
    pub cookie_banners: String,
    #[serde(default = "yes")]
    pub offer_cookie_help: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PermissionsConfig {
    pub camera: String,
    pub microphone: String,
    pub location: String,
    pub ask_once: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PagesConfig {
    pub dark_mode: String,
    pub dark_fallback: String,
    pub loading_bar: bool,
    #[serde(default = "yes")]
    pub ask_before_leaving: bool,
    #[serde(default = "yes")]
    pub stop_repeated_dialogs: bool,
    /// adapt | off: Valerie's page styles on sites whose CSP blocks them (content.js setPageStyle).
    #[serde(default = "adapt")]
    pub strict_sites: String,
    /// allow | muted | block: media that a page starts by itself (self-playing.js).
    pub self_playing_videos: String,
    pub engine: String,
    pub bring_logins_to_chromium: bool,
    pub markdown: bool,
    #[serde(default = "yes")]
    pub json_viewer: bool,
    pub markdown_theme: String,
    pub markdown_outline: bool,
    pub markdown_live: bool,
    pub markdown_edit: String,
    pub pdf_viewer: bool,
    pub pdf_reader: bool,
    pub pdf_reader_pictures: bool,
    pub wait_for_first_draw: bool,
    pub share_process_by_site: bool,
    pub slow_background_tabs: bool,
    pub pause_when_covered: bool,
    pub youtube_sharp_start: bool,
    pub youtube_downloads: bool,
    pub youtube_downloads_except: Vec<String>,
    /// Older switch for `remember_account` (false turns it off).
    #[serde(default = "yes")]
    pub remember_google_account: bool,
    pub quick_full_screen: bool,
    /// What "Page Size…" offers: a name and WIDTHxHEIGHT, or a name and a width.
    pub sizes: Vec<String>,
    /// Going to another tab ends a page's full screen.
    pub tab_switch_ends_full_screen: bool,
    pub error_page: bool,
    pub wait_for_local_server: bool,
    pub offline_game: bool,
    pub offline_game_pick: String,
    pub game_help: bool,
    pub http_sign_in: bool,
    pub client_certificates: bool,
    pub visit_anyway: bool,
    pub crash_reloads_per_minute: u32,
    pub site_print: bool,
    pub game_invites: bool,
    pub game_turn_seconds: u32,
    pub game_skip_button: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TranslateConfig {
    pub language: String,
    pub service: String,
}

fn element_in_menu() -> String {
    "local".into()
}

fn element_html() -> usize {
    3000
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CaptureConfig {
    pub copy_to_clipboard: bool,
    pub save_to_downloads: bool,
    #[serde(default = "yes")]
    pub element_picture: bool,
    #[serde(default = "element_html")]
    pub element_html: usize,
    #[serde(default = "element_in_menu")]
    pub element_in_menu: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LittleWindowConfig {
    pub enabled: bool,
    #[serde(default = "yes")]
    pub reopen: bool,
    pub top_bar: String,
    #[serde(default = "room")]
    pub full_screen_bar: String,
    #[serde(default = "above")]
    pub bar_reveal: String,
    #[serde(default = "reveal_zone")]
    pub reveal_zone: f64,
    #[serde(default = "page_corner_radius")]
    pub page_corner_radius: f64,
    pub space_picker: bool,
    pub copy_button: bool,
    pub keep_open_when_main_closes: bool,
    pub open_links_alone: bool,
    pub keep_one_ready: bool,
    pub remember_size: bool,
    #[serde(default = "yes")]
    pub open_without_reloading: bool,
    #[serde(default = "yes")]
    pub loading_line: bool,
    #[serde(default = "cmd_n")]
    pub new_window_key: String,
    #[serde(default = "yes")]
    pub tabs: bool,
    #[serde(default = "yes")]
    pub command_bar: bool,
    #[serde(default = "yes")]
    pub open_all_tabs: bool,
    pub width: f64,
    pub height: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ProfileConfig {
    pub name: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SpaceConfig {
    pub name: String,
    #[serde(default)]
    pub profile: Option<String>,
    #[serde(default)]
    pub theme: Option<ThemeRef>,
    #[serde(default)]
    pub icon: Option<String>,
    /// The project folder this space is for.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub folder: Option<String>,
    /// Settings that apply while this space is the one you're in (same shape as config.yaml).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub settings: Option<Value>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(untagged)]
pub enum ThemeRef {
    Named(String),
    Inline(Theme),
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Theme {
    #[serde(default = "dark")]
    pub mode: String,
    pub background: Vec<String>,
    pub accent: String,
    #[serde(default)]
    pub foreground: Option<String>,
}

fn dark() -> String {
    "dark".into()
}

/// Spaces for projects (projects.rs).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ProjectsConfig {
    pub own_localhost: bool,
    pub sign_ins_come_back: bool,
    pub pull_requests: Vec<String>,
    pub open: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RememberAccountConfig {
    pub enabled: bool,
    pub sites: Vec<AccountSite>,
}

/// A site whose address names which signed-in account it shows (`remember_account.sites`).
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct AccountSite {
    #[serde(rename = "match")]
    pub pattern: String,
    #[serde(default)]
    pub query: String,
    #[serde(default)]
    pub path: String,
    #[serde(default)]
    pub skip: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Route {
    #[serde(rename = "match")]
    pub pattern: String,
    pub space: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(untagged)]
pub enum Binding {
    Name(String),
    Full(Command),
}

impl Binding {
    pub fn command(&self) -> Option<Command> {
        match self {
            Binding::Name(n) => Command::from_name(n),
            Binding::Full(c) => Some(c.clone()),
        }
    }
}

fn hint_mode_once() -> String {
    "once".into()
}

fn hint_timeout_default() -> u64 {
    30
}

fn ff_prepare_tabs_default() -> usize {
    10
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct VimConfig {
    pub enabled: bool,
    pub key_timeout_ms: f64,
    pub scroll_step: f64,
    pub smooth_scroll: bool,
    pub scroll_duration_ms: f64,
    pub hold_to_accelerate: bool,
    pub block_autofocus: bool,
    pub jump_to_text_box: bool,
    pub hold_delay_ms: f64,
    pub hold_scroll_speed: f64,
    pub hold_scroll_acceleration: f64,
    pub hold_scroll_max_speed: f64,
    pub hint_characters: String,
    #[serde(default)]
    pub hints_use_scroll_keys: bool,
    pub hint_labels: String,
    pub remember_hints: bool,
    #[serde(default = "hint_mode_once")]
    pub hint_mode: String,
    #[serde(default = "hint_timeout_default")]
    pub hint_timeout: u64,
    #[serde(default = "yes")]
    pub ff_keeps_hints: bool,
    #[serde(default = "yes")]
    pub ff_follows_tabs: bool,
    #[serde(default = "ff_prepare_tabs_default")]
    pub ff_prepare_tabs: usize,
    pub copy_zones: f64,
    pub excluded_hosts: Vec<String>,
    pub pass_at_edge: Vec<String>,
    pub bindings: BTreeMap<String, Option<serde_json::Value>>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct McpConfig {
    pub enabled: bool,
    pub port: u16,
    pub web_tools: bool,
    /// "ask" | "always" | "never"
    pub connect_ai_apps: String,
    /// Minutes before an unused hidden agent tab goes to sleep; it closes after 24 times as long (0 = never).
    pub hidden_tabs_close_after: u64,
    /// Minutes after an agent ends until its hidden tabs close (0 = they wait as long as any other).
    pub finished_agents_tabs_close_after: u64,
    pub hidden_tabs_max: usize,
    /// Agents can see and use the small windows sites open ("Sign in with Google").
    #[serde(default = "yes")]
    pub popup_windows: bool,
    pub ask_user: bool,
    /// "ask" | "allow" | "read_only" | "refuse": what a program that hasn't used Valerie before gets (programs.rs).
    #[serde(default = "ask_word")]
    pub new_programs: String,
    /// The space whose logins agents' own tabs use: "" (the one you're in), a space's name, or "clean".
    #[serde(default)]
    pub agent_space: String,
    #[serde(default = "yes")]
    pub log_sites: bool,
    #[serde(default = "yes")]
    pub install_skill: bool,
    /// "away" | "always" | "never"
    pub ask_on_phone: String,
    /// "when_asked" | "always" | "never" (true and false from older settings files mean always and never).
    #[serde(deserialize_with = "network_log_mode")]
    pub network_log: String,
    pub ask_before_paying: bool,
    /// Ask the person each time an agent quits or restarts Valerie.
    #[serde(default)]
    pub ask_before_quitting: bool,
    /// Agents' clicks as real mouse clicks inside the page (macOS, Windows), which sites trust; false sends script clicks.
    pub real_clicks: bool,
    pub paying_words: Vec<String>,
    pub answer_in_background: bool,
    pub start_when_needed: bool,
    pub quit_when_unused_minutes: f64,
    /// "outline" | "json": what agents get from snapshot.
    #[serde(default = "outline")]
    pub snapshot_format: String,
    #[serde(default = "yes")]
    pub stable_refs: bool,
    /// Most controls one snapshot lists before it keeps to what's on screen (0 = no limit).
    #[serde(default = "snapshot_max")]
    pub snapshot_max: usize,
    /// List the controls of frames from other sites too (payment forms), so agents can work in them.
    #[serde(default = "yes")]
    pub snapshot_frames: bool,
    #[serde(default = "yes")]
    pub report_changes: bool,
    /// Go on as soon as the page has reacted to an action, instead of after a third of a second without a change.
    #[serde(default = "yes")]
    pub quick_actions: bool,
    /// An agent's page tools act on the tab it used last, not on the one in front of you.
    #[serde(default = "yes")]
    pub stay_on_own_tab: bool,
    /// Agents may film a tab they're working in (record_video).
    #[serde(default = "yes")]
    pub record_video: bool,
    /// Those videos show the address, each step in words and the pointer.
    #[serde(default = "yes")]
    pub video_captions: bool,
    #[serde(default = "video_minutes")]
    pub video_minutes: u64,
    #[serde(default = "yes")]
    pub scripts: bool,
    /// Pages can offer agents tools of their own (WebMCP, `navigator.modelContext`), which page_tools and use_page_tool reach.
    #[serde(default = "yes")]
    pub page_tools: bool,
    /// Wrap what agents read from pages in a fence saying it's the site's words, not instructions.
    #[serde(default = "yes")]
    pub mark_page_text: bool,
    /// Sites agents may not use (they're refused before anything loads), and, if any are listed, the only ones they may.
    #[serde(default)]
    pub blocked_sites: Vec<String>,
    #[serde(default)]
    pub allowed_sites: Vec<String>,
    /// Sites where agents do anything without asking you first, payments included.
    #[serde(default)]
    pub always_allow_sites: Vec<String>,
    /// Questions about an agent's action have an "Always allow on this site" button.
    #[serde(default = "yes")]
    pub offer_always_allow: bool,
    /// Tool sets agents see besides the core ones (mcp::TOOL_SETS): dev, browser, valerie, or all.
    #[serde(default = "default_tool_sets")]
    pub tool_sets: Vec<String>,
    /// Hide email addresses, phone numbers, card numbers and keys in page text before agents get it.
    #[serde(default)]
    pub redact_personal: bool,
    /// extract remembers a site's selectors under a name (recipe) so later calls reuse them.
    #[serde(default = "yes")]
    pub extract_recipes: bool,
    /// Long tool calls can run as MCP tasks: the agent gets a handle and collects the answer later.
    #[serde(default = "yes")]
    pub tasks: bool,
    /// crawl (and the Firecrawl API): pages fetched from a site at once, whether they're fetched with the user's logins,
    /// and whether robots.txt is followed.
    #[serde(default = "crawl_pages_at_once")]
    pub crawl_pages_at_once: usize,
    #[serde(default = "yes")]
    pub crawl_with_logins: bool,
    #[serde(default = "yes")]
    pub crawl_follows_robots: bool,
    /// Answer the Firecrawl v2 API (scrape, crawl, batch scrape, map, search) on this port, with the MCP token as the key.
    #[serde(default = "yes")]
    pub firecrawl_api: bool,
}

fn crawl_pages_at_once() -> usize {
    8
}

fn video_minutes() -> u64 {
    5
}

fn snapshot_max() -> usize {
    200
}

fn default_tool_sets() -> Vec<String> {
    vec!["dev".into()]
}

fn title_scroll_mode<'de, D: serde::Deserializer<'de>>(d: D) -> std::result::Result<String, D::Error> {
    network_log_mode(d)
}

/// The phone reads a bare `off` as false, so false is `off` here too.
fn link_tap<'de, D: serde::Deserializer<'de>>(d: D) -> std::result::Result<String, D::Error> {
    Ok(match network_log_mode(d)?.as_str() {
        "always" => "background_tab".into(),
        "never" => "off".into(),
        s => s.into(),
    })
}

fn gesture<'de, D: serde::Deserializer<'de>>(d: D) -> std::result::Result<String, D::Error> {
    Ok(match network_log_mode(d)?.as_str() {
        "never" => "off".into(),
        s => s.into(),
    })
}

fn widget_height() -> f64 {
    160.0
}

fn page_tap<'de, D: serde::Deserializer<'de>>(d: D) -> std::result::Result<String, D::Error> {
    Ok(match network_log_mode(d)?.as_str() {
        "always" => "command_bar".into(),
        "never" => "off".into(),
        s => s.into(),
    })
}

fn saved_tab_tap<'de, D: serde::Deserializer<'de>>(d: D) -> std::result::Result<String, D::Error> {
    Ok(match network_log_mode(d)?.as_str() {
        "always" => "close".into(),
        "never" => "off".into(),
        s => s.into(),
    })
}

/// `mobile.haptics` was true or false before it had levels.
fn haptics_level<'de, D: serde::Deserializer<'de>>(d: D) -> std::result::Result<String, D::Error> {
    Ok(match network_log_mode(d)?.as_str() {
        "always" => "full".into(),
        "never" => "off".into(),
        s => s.into(),
    })
}

fn network_log_mode<'de, D: serde::Deserializer<'de>>(d: D) -> std::result::Result<String, D::Error> {
    #[derive(Deserialize)]
    #[serde(untagged)]
    enum Mode {
        Old(bool),
        New(String),
    }
    Ok(match Mode::deserialize(d)? {
        Mode::Old(true) => "always".into(),
        Mode::Old(false) => "never".into(),
        Mode::New(s) => s,
    })
}

/// The list of shortcuts that holding ⌘ shows.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ShortcutListConfig {
    pub on_hold: bool,
    pub after_ms: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct MarketplaceConfig {
    pub index: String,
    pub repo: String,
    pub offer_to_share: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TriageConfig {
    pub file_issues: bool,
    pub repo: String,
    /// Where the phone's "Report a Bug" sends an email when it isn't signed in to GitHub.
    #[serde(default)]
    pub email: String,
    /// "Submit a Ticket / Issue": hours of Valerie's log the form attaches.
    #[serde(default = "log_hours")]
    pub log_hours: u64,
    /// That form's "have my AI look into it first" box starts ticked (when an AI is set up).
    #[serde(default = "yes")]
    pub ai_diagnosis: bool,
    /// When Valerie notices a problem (it crashed, a page keeps crashing), it asks once whether to send a ticket.
    #[serde(default = "yes")]
    pub offer_ticket: bool,
}

fn log_hours() -> u64 {
    24
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UpdatesConfig {
    pub check: bool,
    pub every_hours: f64,
    pub install: String,
    pub feed: String,
    pub channel: String,
    pub roll_back_on_crash: bool,
}

impl UpdatesConfig {
    /// Where to look for updates: the edge feed on the edge channel (unless `feed` points somewhere of its own).
    pub fn feed_url(&self) -> String {
        if self.channel == "edge" && (self.feed.is_empty() || self.feed == crate::update::STABLE_FEED) {
            crate::update::EDGE_FEED.to_string()
        } else {
            self.feed.clone()
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SyncConfig {
    /// github, icloud or google (`src/cloud.rs` has the last two).
    pub through: String,
    /// Show iCloud among the ways to set up sync.
    pub offer_icloud: bool,
    pub repo: String,
    pub device: String,
    pub interval_minutes: f64,
    pub start_over_after_commits: u64,
    pub on_change: bool,
    pub delay_seconds: f64,
    pub repo_name: String,
    pub github_client_id: String,
    pub google_client_id: String,
    pub google_client_secret: String,
    pub encrypt: bool,
    pub passwords: bool,
    /// Send tabs to other devices, and open the ones they send here.
    pub send_tabs: bool,
    pub ask_before_plugins: bool,
    pub repo_key: bool,
}

impl SyncConfig {
    /// Whether this computer syncs. A way that Valerie doesn't know is none at all.
    pub fn on(&self) -> bool {
        match self.through.as_str() {
            "github" => !self.repo.is_empty(),
            "icloud" | "google" => true,
            _ => false,
        }
    }

    /// Where it syncs, for people.
    pub fn place(&self) -> &str {
        match self.through.as_str() {
            "icloud" => "iCloud",
            "google" => "Google Drive",
            _ => &self.repo,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PasswordsConfig {
    pub enabled: bool,
    pub save_prompt_seconds: f64,
    /// Offer to save and fill logins in frames inside a page too (`ui/frame-logins.js`).
    pub in_frames: bool,
    /// "Fill In: <site>" rows and "Fill In Password…" in the command bar.
    pub fill_from_command_bar: bool,
    /// Filling in from the command bar also copies the password (for 45 seconds).
    pub fill_copies_password: bool,
    /// Ask before "Fill In" puts a login into a site other than the one it was saved for.
    pub ask_before_other_site: bool,
    pub offer_passkeys: String,
    pub phone_passkeys: bool,
    pub passkey_safari_button: String,
    pub passkeys_through_safari: bool,
    pub passkey_note: bool,
    pub explain_keychain_prompt: bool,
    pub fewer_keychain_prompts: bool,
    /// Mac store for saved items: "modern" (data protection keychain, Developer ID builds only) or "classic".
    pub mac_keychain: String,
    /// With the modern store, sync saved items through iCloud Keychain.
    pub icloud_keychain: bool,
    /// Where the key sealing sites' saved keys lives on Mac: "valerie" (a file, never asks) or "keychain".
    pub webcrypto_key: String,
    /// One-time codes (TOTP) for saved logins: add, show, copy and offer to fill them.
    pub one_time_codes: bool,
    /// Offer logins saved in other spaces' vaults below this space's own, behind an "Other spaces" row.
    pub other_spaces: bool,
    /// Remember the login picked on a site and fill it there by itself next time (and on the next step).
    pub remember_choice: bool,
    pub shared: Vec<SharedVault>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SharedVault {
    pub name: String,
    pub profiles: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BlockingConfig {
    pub enabled: bool,
    pub lists: Vec<String>,
    pub allow: Vec<String>,
    /// Let fraud-check scripts load that sign-in and checkout pages wait for (`config/fraud-checks.txt`).
    pub allow_fraud_checks: bool,
    /// Take the ads out of YouTube's player and pages (`ui/youtube-ads.js`).
    pub youtube_ads: bool,
    pub refresh_days: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AgentsConfig {
    pub timeout_minutes: f64,
    /// Make the changes to Valerie that you ask for on your phone (`src/phone_requests.rs`).
    pub phone_requests: bool,
    /// Name the company next to an AI app in the welcome guide: "Codex (OpenAI)".
    pub provider_names: bool,
    /// Offer an AI app's own download page in the welcome guide when installing it fails.
    pub setup_help_link: bool,
    /// On Windows, install an AI app in the background instead of in a terminal window.
    pub quiet_install: bool,
    pub available: BTreeMap<String, Option<AgentDef>>,
    pub models: BTreeMap<String, Vec<String>>,
    #[serde(rename = "use")]
    pub use_for: AgentUse,
    pub default: String,
    /// Model passed to the agent CLI; empty = the CLI's own default.
    pub model: String,
    pub space: String,
    pub jobs: Vec<AgentJob>,
    /// Added to every agent's instructions (after Valerie's own safety rules).
    pub instructions: String,
    /// Added for one job: chat, find, tasks, customize.
    pub instructions_for: BTreeMap<String, String>,
    /// Use an installed agent when the chosen one isn't on this computer.
    pub fallback: bool,
    /// Say an installed agent stood in: "once" on each computer, or "every_launch".
    pub fallback_note: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AgentJob {
    pub name: String,
    pub prompt: String,
    #[serde(default)]
    pub agent: Option<String>,
    #[serde(default)]
    pub model: Option<String>,
    /// Interval like "30m", "6h", "1d".
    #[serde(default)]
    pub every: Option<String>,
    /// Daily local time "HH:MM".
    #[serde(default)]
    pub at: Option<String>,
    #[serde(default = "yes")]
    pub enabled: bool,
}

fn above() -> String {
    "above".into()
}

fn adapt() -> String {
    "adapt".into()
}

fn reveal_zone() -> f64 {
    24.0
}

fn page_corner_radius() -> f64 {
    10.0
}

fn room() -> String {
    "room".into()
}

fn cmd_n() -> String {
    "CmdOrCtrl+N".into()
}

fn ask_word() -> String {
    "ask".into()
}
fn outline() -> String {
    "outline".into()
}

fn yes() -> bool {
    true
}

/// Parse "90s", "30m", "6h", "1d" into seconds.

/// Tests that point VALERIE_CONFIG_DIR somewhere take turns (the environment is shared by every test thread).
#[cfg(test)]
pub static TEST_DIRS: std::sync::Mutex<()> = std::sync::Mutex::new(());

pub fn config_dir() -> PathBuf {
    if let Ok(d) = std::env::var("VALERIE_CONFIG_DIR") {
        return PathBuf::from(d);
    }
    dirs::home_dir().unwrap_or_default().join(".config").join("valerie")
}

pub fn data_dir() -> PathBuf {
    if let Ok(d) = std::env::var("VALERIE_DATA_DIR") {
        return PathBuf::from(d);
    }
    dirs::data_dir().unwrap_or_default().join("Valerie")
}

/// The picture on this computer that `start_background` names (with ~ expanded), if it names one.
pub fn start_background_file(v: &str) -> Option<PathBuf> {
    let v = v.trim();
    let home = v.strip_prefix("~/").map(|r| dirs::home_dir().unwrap_or_default().join(r));
    home.or_else(|| (v.starts_with('/') || v.get(1..3) == Some(":\\")).then(|| PathBuf::from(v)))
}

/// Set one setting in the user's config.yaml (`path` like ["agents", "default"], `value` written as YAML), keeping
/// the rest of the file and its comments. Only falls back to rewriting the file if the key sits inside a one-line
/// `{ … }` block.
pub fn set_setting(path: &[&str], value: &str) -> Result<()> {
    let file = config_path();
    let text = existing_text(&file)?.unwrap_or_default();
    let new = match set_in_text(&text, path, value) {
        Some(t) => t,
        None => {
            // Starting afresh from a file with a mistake in it would lose everything else in it.
            let mut v: serde_yaml::Value = serde_yaml::from_str(&text).context("config.yaml has a mistake in it, so nothing was changed (valerie check-config says where)")?;
            if v.is_null() {
                v = serde_yaml::Value::Mapping(Default::default());
            }
            anyhow::ensure!(v.is_mapping(), "config.yaml isn't a list of settings, so nothing was changed");
            let mut at = &mut v;
            for k in path {
                if !at.get(*k).is_some_and(|x| x.is_mapping()) {
                    at[*k] = serde_yaml::Value::Mapping(Default::default());
                }
                at = &mut at[*k];
            }
            *at = serde_yaml::from_str(value)?;
            serde_yaml::to_string(&v)?
        }
    };
    replace_file(&file, &new)
}

/// A settings file's text; None if there is none. A file that's there but can't be read is an error, not an empty one.
fn existing_text(file: &std::path::Path) -> Result<Option<String>> {
    match std::fs::read_to_string(file) {
        Ok(t) => Ok(Some(t)),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e).with_context(|| format!("couldn't read {}, so nothing was changed", file.display())),
    }
}

/// Writes the whole file or nothing, through a link to where it really is (settings kept in a dotfiles folder).
fn replace_file(file: &std::path::Path, text: &str) -> Result<()> {
    let real = std::fs::canonicalize(file).unwrap_or_else(|_| file.to_path_buf());
    let tmp = real.with_extension("yaml.tmp");
    std::fs::write(&tmp, text)?;
    if let Ok(m) = std::fs::metadata(&real) {
        let _ = std::fs::set_permissions(&tmp, m.permissions());
    }
    std::fs::rename(tmp, real)?;
    Ok(())
}

/// `set_setting` on text; None when a parent key holds a one-line value it can't edit in place.
pub(crate) fn set_in_text(text: &str, path: &[&str], value: &str) -> Option<String> {
    let mut lines: Vec<String> = text.lines().map(str::to_string).collect();
    let indent_of = |l: &str| l.len() - l.trim_start().len();
    let blank = |l: &str| l.trim().is_empty() || l.trim_start().starts_with('#');
    let (mut start, mut end, mut indent) = (0, lines.len(), 0);
    for (depth, key) in path.iter().enumerate() {
        let last = depth + 1 == path.len();
        let found = (start..end).find(|&i| {
            let l = &lines[i];
            !blank(l) && indent_of(l) == indent && l.trim_start().strip_prefix(*key).is_some_and(|r| r.starts_with(':'))
        });
        match found {
            Some(i) => {
                let rest = lines[i].trim_start()[key.len() + 1..].to_string();
                let rest = rest.split(" #").next().unwrap_or("").trim().to_string();
                if last {
                    lines[i] = format!("{}{key}: {value}", " ".repeat(indent));
                    // A block value (a list or map on the lines below) is replaced too, not left behind.
                    let below = (i + 1..end).find(|&j| !blank(&lines[j]) && (indent_of(&lines[j]) <= indent && !lines[j].trim_start().starts_with("- ") || indent_of(&lines[j]) < indent)).unwrap_or(end);
                    let last_child = (i + 1..below).rev().find(|&j| !blank(&lines[j])).map_or(i, |j| j);
                    lines.drain(i + 1..=last_child);
                    return Some(lines.join("\n") + "\n");
                }
                if !rest.is_empty() {
                    return None;
                }
                let block_end = (i + 1..end).find(|&j| !blank(&lines[j]) && indent_of(&lines[j]) <= indent).unwrap_or(end);
                let child = (i + 1..block_end).find(|&j| !blank(&lines[j])).map(|j| indent_of(&lines[j])).unwrap_or(indent + 2);
                (start, end, indent) = (i + 1, block_end, child);
            }
            None => {
                // Add the missing keys at the end of the parent block (or the file).
                let mut add = Vec::new();
                let mut ind = indent;
                for (k, key) in path[depth..].iter().enumerate() {
                    if depth + k + 1 == path.len() {
                        add.push(format!("{}{key}: {value}", " ".repeat(ind)));
                    } else {
                        add.push(format!("{}{key}:", " ".repeat(ind)));
                        ind += 2;
                    }
                }
                let mut at = end;
                while at > start && lines[at - 1].trim().is_empty() {
                    at -= 1;
                }
                if depth == 0 && at > 0 {
                    add.insert(0, String::new());
                }
                for (k, l) in add.into_iter().enumerate() {
                    lines.insert(at + k, l);
                }
                return Some(lines.join("\n") + "\n");
            }
        }
    }
    None
}

/// What config/default.yaml says about a setting (`["sidebar", "tab_height"]`): its line and comments, or the whole
/// section with its banner for a section. None when it isn't a setting.
pub fn reference(path: &[&str]) -> Option<String> {
    let lines: Vec<&str> = DEFAULT_YAML.lines().collect();
    let indent_of = |l: &str| l.len() - l.trim_start().len();
    let blank = |l: &str| l.trim().is_empty() || l.trim_start().starts_with('#');
    let (mut start, mut end, mut indent) = (0, lines.len(), 0);
    for (depth, key) in path.iter().enumerate() {
        let i = (start..end).find(|&i| !blank(lines[i]) && indent_of(lines[i]) == indent && lines[i].trim_start().strip_prefix(*key).is_some_and(|r| r.starts_with(':')))?;
        let block_end = (i + 1..end).find(|&j| !blank(lines[j]) && indent_of(lines[j]) <= indent).unwrap_or(end);
        if depth + 1 == path.len() {
            let mut from = i;
            while from > start && lines[from - 1].trim_start().starts_with('#') && indent_of(lines[from - 1]) == indent {
                from -= 1;
            }
            let mut to = block_end;
            while to > i + 1 && lines[to - 1].trim().is_empty() {
                to -= 1;
            }
            return Some(lines[from..to].join("\n"));
        }
        let child = (i + 1..block_end).find(|&j| !blank(lines[j])).map(|j| indent_of(lines[j]))?;
        (start, end, indent) = (i + 1, block_end, child);
    }
    None
}

/// Change one setting the way an agent asks to (`value` is YAML or JSON): only real settings, and the file goes back
/// to how it was if Valerie can't load the result. In this-mac.yaml when `this_computer`.
pub fn change_setting(path: &[&str], value: &str, this_computer: bool) -> Result<()> {
    let def: Value = serde_yaml::from_str(DEFAULT_YAML)?;
    let mut at = &def;
    for (i, k) in path.iter().enumerate() {
        if FREE_FORM.contains(&path[..i].join(".").as_str()) {
            break;
        }
        at = at.get(*k).with_context(|| format!("`{}` isn't a setting; look in get_settings for the right name", path[..=i].join(".")))?;
    }
    let parsed: Value = serde_yaml::from_str(value).with_context(|| format!("{value:?} isn't a value Valerie can read"))?;
    let text = serde_json::to_string(&parsed)?;
    let file = if this_computer { this_mac_path() } else { config_path() };
    let before = std::fs::read_to_string(&file).ok();
    let (known, _) = crate::config_problems();
    if this_computer { set_this_mac_setting(path, &text)? } else { set_setting(path, &text)? }
    let new: Vec<String> = crate::config_problems().0.into_iter().filter(|p| !known.contains(p)).collect();
    if !new.is_empty() {
        match before {
            Some(b) => std::fs::write(&file, b)?,
            None => std::fs::remove_file(&file)?,
        }
        anyhow::bail!("nothing changed, because {}", new.join("; "));
    }
    Ok(())
}

/// Once per computer: `sidebar.kept_section: false` in the user's files becomes `true` (the Kept list holds folders,
/// and older guides switched it off for a "simpler" sidebar). Turning it off again afterwards sticks.
#[cfg(not(test))]
fn kept_back_on() {
    let done = data_dir().join("kept-section-on");
    if done.exists() {
        return;
    }
    for path in [config_path(), this_mac_path()] {
        let Ok(text) = std::fs::read_to_string(&path) else { continue };
        let fixed = kept_on(&text);
        if fixed != text {
            match std::fs::write(&path, fixed) {
                Ok(()) => crate::log::line("config", format!("turned the Kept list back on in {}", path.display())),
                Err(e) => return crate::log::line("config", format!("couldn't turn the Kept list back on in {}: {e}", path.display())),
            }
        }
    }
    let _ = std::fs::create_dir_all(data_dir());
    let _ = std::fs::write(done, "");
}

/// `kept_section: false` (block or `{ … }` style, any spacing) as `true`, the rest of the text untouched.
fn kept_on(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(i) = rest.find("kept_section") {
        let (head, tail) = rest.split_at(i + "kept_section".len());
        out.push_str(head);
        let after = tail.trim_start_matches([' ', '\t']);
        let Some(value) = after.strip_prefix(':') else { rest = tail; continue };
        let value_start = value.len() - value.trim_start_matches([' ', '\t']).len();
        let word = &value[value_start..];
        let ends = |w: &str| w.chars().next().map_or(true, |c| !c.is_alphanumeric() && c != '_');
        if word.starts_with("false") && ends(&word[5..]) {
            out.push_str(&tail[..tail.len() - value.len()]);
            out.push_str(&value[..value_start]);
            out.push_str("true");
            rest = &word[5..];
        } else {
            rest = tail;
        }
    }
    out.push_str(rest);
    out
}

pub fn config_path() -> PathBuf {
    config_dir().join("config.yaml")
}

/// Settings for this computer only: merged over config.yaml, never synced.
pub fn this_mac_path() -> PathBuf {
    config_dir().join("this-mac.yaml")
}

/// Whether your own files name this setting, whatever they say.
pub fn is_set(section: &str, key: &str) -> bool {
    [config_path(), this_mac_path()].iter().any(|p| {
        let v = std::fs::read_to_string(p).ok().and_then(|t| serde_yaml::from_str::<Value>(&t).ok());
        v.is_some_and(|v| v.get(section).is_some_and(|s| s.get(key).is_some()))
    })
}

/// `set_setting` for this computer only (this-mac.yaml).
pub fn set_this_mac_setting(path: &[&str], value: &str) -> Result<()> {
    let file = this_mac_path();
    let text = existing_text(&file)?.unwrap_or_else(|| "# Settings for this computer only (they win over config.yaml and never sync).\n".into());
    let new = set_in_text(&text, path, value).context("this-mac.yaml has a one-line block there")?;
    std::fs::create_dir_all(config_dir())?;
    replace_file(&file, &new)
}

/// Whether an agent CLI is on this computer (checked at most every 30 seconds, so installing one is noticed).
pub fn installed(cli: &str) -> bool {
    use std::sync::Mutex;
    static SEEN: Mutex<Option<(std::time::Instant, BTreeMap<String, bool>)>> = Mutex::new(None);
    let mut seen = SEEN.lock().unwrap_or_else(|e| e.into_inner());
    if seen.as_ref().is_none_or(|(t, _)| t.elapsed() > std::time::Duration::from_secs(30)) {
        *seen = Some((std::time::Instant::now(), BTreeMap::new()));
    }
    let map = &mut seen.as_mut().expect("just set").1;
    *map.entry(cli.to_string()).or_insert_with(|| crate::ai::kind(cli).is_some_and(|k| crate::ai::find_bin(k, &crate::ai::search_path()).is_some()))
}

static FALLBACK_NOTE: std::sync::Mutex<(Vec<String>, Option<String>)> = std::sync::Mutex::new((Vec::new(), None));

fn note_fallback(missing: &str, using: &str) {
    let mut n = FALLBACK_NOTE.lock().unwrap_or_else(|e| e.into_inner());
    let pair = format!("{missing}>{using}");
    if !n.0.contains(&pair) {
        n.0.push(pair);
        let title = |id: &str| crate::ai::kind(id).map_or(id.to_string(), |k| k.title.to_string());
        n.1 = Some(format!("{} isn't on this computer, so Valerie is using {} here", title(missing), title(using)));
    }
}

/// A message to show once when an agent stood in for one that isn't installed here.
pub fn take_fallback_note() -> Option<String> {
    FALLBACK_NOTE.lock().unwrap_or_else(|e| e.into_inner()).1.take()
}

/// Whether this computer hasn't shown this stand-in message before (and remember it has now).
pub fn note_is_new(note: &str) -> bool {
    note_is_new_in(&data_dir().join("stand-in-notes"), note)
}

fn note_is_new_in(file: &Path, note: &str) -> bool {
    let seen = std::fs::read_to_string(file).unwrap_or_default();
    if seen.lines().any(|l| l == note) {
        return false;
    }
    let _ = std::fs::write(file, format!("{seen}{note}\n"));
    true
}

/// A random name for this installation that never changes (unlike the hostname, which macOS renumbers when another
/// device on the network has the same name). Names this machine's files in the sync repo.
pub fn device_id() -> String {
    let path = data_dir().join("device-id");
    if let Some(id) = std::fs::read_to_string(&path).ok().map(|s| s.trim().to_string()).filter(|s| s.len() >= 8) {
        return id;
    }
    let id = crate::crypt::hex(&crate::crypt::random::<6>());
    let _ = std::fs::create_dir_all(data_dir());
    let _ = std::fs::write(&path, &id);
    id
}

/// User values override defaults key by key; lists replace wholesale; `null` removes a map entry.
/// Settings whose keys are names you choose (shortcuts, sites, themes…) rather than fixed options.
const FREE_FORM: &[&str] = &[
    "keybindings", "site_search", "bangs", "site_profiles", "themes", "vim.bindings", "command_bar.result_weights", "agents.available", "agents.models",
    "ai_actions", "notifications.sites", "global_keybindings", "sites", "menu.rename", "menu.commands", "agents.instructions_for",
];

/// Keys in the user's config that aren't Valerie settings (usually typos, which would otherwise be silently
/// ignored), each with the closest real key when there is one.
pub fn unknown_keys(user_text: &str) -> Vec<String> {
    fn distance(a: &str, b: &str) -> usize {
        let b: Vec<char> = b.chars().collect();
        let mut row: Vec<usize> = (0..=b.len()).collect();
        for (i, ca) in a.chars().enumerate() {
            let mut prev = row[0];
            row[0] = i + 1;
            for j in 0..b.len() {
                let cur = row[j + 1];
                row[j + 1] = (prev + usize::from(ca != b[j])).min(row[j] + 1).min(cur + 1);
                prev = cur;
            }
        }
        row[b.len()]
    }
    fn walk(path: &str, user: &Value, def: &Value, out: &mut Vec<String>) {
        let (Value::Mapping(u), Value::Mapping(d)) = (user, def) else { return };
        if FREE_FORM.contains(&path) {
            return;
        }
        for (k, v) in u {
            let Some(key) = k.as_str() else { continue };
            let full = if path.is_empty() { key.to_string() } else { format!("{path}.{key}") };
            match d.get(k) {
                Some(dv) => walk(&full, v, dv, out),
                None => {
                    let close = d.keys().filter_map(Value::as_str).map(|c| (distance(key, c), c)).filter(|(n, _)| *n <= 3).min();
                    out.push(match close {
                        Some((_, c)) => format!("`{full}` isn't a setting (did you mean `{c}`?)"),
                        None => format!("`{full}` isn't a setting"),
                    });
                }
            }
        }
    }
    let (Ok(user), Ok(def)) = (serde_yaml::from_str::<Value>(user_text), serde_yaml::from_str::<Value>(DEFAULT_YAML)) else { return vec![] };
    let mut out = Vec::new();
    walk("", &user, &def, &mut out);
    out
}

/// What `shortcuts_like` takes.
pub const SHORTCUTS_LIKE: &[&str] = &["valerie", "arc", "helium", "chrome", "edge", "firefox", "safari"];

/// The keybindings another browser's users expect, laid over Valerie's defaults; Valerie's own move to ⌥.
pub fn shortcuts_like_keys(browser: &str) -> Option<Value> {
    let mac = cfg!(target_os = "macos");
    // Every browser: new tab and window, bookmark, save, open, Ctrl+Tab in order. Valerie's own move to ⌥ / Alt.
    let common = r#"
"CmdOrCtrl+T": new_tab
"CmdOrCtrl+N": new_window
"CmdOrCtrl+D": toggle_favorite
"CmdOrCtrl+S": save_page
"CmdOrCtrl+O": open_file
"CmdOrCtrl+U": view_source
"Ctrl+Tab": next_tab
"CmdOrCtrl+Shift+B": { cmd: toggle_block, id: bookmarks }
"CmdOrCtrl+Alt+J": open_chats
"CmdOrCtrl+Alt+K": open_command_bar
"CmdOrCtrl+Alt+S": toggle_sidebar
"CmdOrCtrl+Alt+N": { cmd: new_chat, in_project: true }
"CmdOrCtrl+Alt+O": move_to_main_window
"#;
    // Arc's are mostly Valerie's own already.
    if browser == "arc" {
        return serde_yaml::from_str(r#"
"CmdOrCtrl+T": new_tab
"CmdOrCtrl+N": new_window
"CmdOrCtrl+D": toggle_pin
"CmdOrCtrl+Shift+K": clear_today_tabs
"CmdOrCtrl+Alt+N": new_little_window
"CmdOrCtrl+Y": history
"CmdOrCtrl+Alt+J": open_chats
"CmdOrCtrl+Alt+K": open_command_bar
"CmdOrCtrl+Alt+Shift+N": { cmd: new_chat, in_project: true }
"#).ok();
    }
    let own = match (browser, mac) {
        ("valerie", _) => return None,
        ("chrome" | "helium" | "edge", true) => r#"
"CmdOrCtrl+Y": history
"CmdOrCtrl+Shift+J": downloads
"CmdOrCtrl+Alt+L": downloads
"CmdOrCtrl+Shift+Backspace": clear_cache_and_cookies
"CmdOrCtrl+Alt+Right": next_tab
"CmdOrCtrl+Alt+Left": prev_tab
"#,
        ("chrome" | "helium" | "edge", false) => r#"
"Ctrl+H": history
"Ctrl+J": downloads
"Ctrl+Shift+Delete": clear_cache_and_cookies
"Ctrl+K": { cmd: open_command_bar, mode: current }
"Ctrl+E": { cmd: open_command_bar, mode: current }
"Ctrl+Shift+I": dev_tools
"F12": dev_tools
"F5": reload
"Alt+Left": back
"Alt+Right": forward
"#,
        ("firefox", true) => r#"
"CmdOrCtrl+Shift+H": history
"CmdOrCtrl+Shift+J": downloads
"CmdOrCtrl+Shift+P": new_private_window
"CmdOrCtrl+Shift+Backspace": clear_cache_and_cookies
"CmdOrCtrl+B": toggle_sidebar
"CmdOrCtrl+K": { cmd: open_command_bar, mode: current }
"CmdOrCtrl+Alt+Right": next_tab
"CmdOrCtrl+Alt+Left": prev_tab
"#,
        ("firefox", false) => r#"
"Ctrl+H": history
"Ctrl+J": downloads
"Ctrl+Shift+Y": downloads
"Ctrl+Shift+P": new_private_window
"Ctrl+Shift+Delete": clear_cache_and_cookies
"Ctrl+B": toggle_sidebar
"Ctrl+K": { cmd: open_command_bar, mode: current }
"Ctrl+E": { cmd: open_command_bar, mode: current }
"Ctrl+Shift+I": dev_tools
"F12": dev_tools
"F5": reload
"Alt+Left": back
"Alt+Right": forward
"#,
        ("safari", _) => r#"
"CmdOrCtrl+Y": history
"CmdOrCtrl+Alt+L": downloads
"CmdOrCtrl+Shift+L": toggle_sidebar
"CmdOrCtrl+Shift+R": reader_view
"CmdOrCtrl+Alt+R": hard_reload
"CmdOrCtrl+Shift+]": next_tab
"CmdOrCtrl+Shift+[": prev_tab
"CmdOrCtrl+Alt+E": clear_cache
"#,
        _ => return None,
    };
    // Edge's vertical tabs switch.
    let edge = if browser == "edge" { "\"CmdOrCtrl+Shift+Comma\": toggle_tab_bar_position\n" } else { "" };
    serde_yaml::from_str(&format!("{common}{own}{edge}")).ok()
}

pub fn merge(base: &mut Value, over: Value) {
    match (base, over) {
        (Value::Mapping(b), Value::Mapping(o)) => {
            for (k, v) in o {
                match b.get_mut(&k) {
                    Some(bv @ Value::Mapping(_)) if v.is_mapping() => merge(bv, v),
                    _ => {
                        b.insert(k, v);
                    }
                }
            }
        }
        (b, o) => *b = o,
    }
}

#[cfg(not(test))]
static LIVE_CONFIG: std::sync::OnceLock<std::sync::RwLock<Option<std::sync::Arc<Config>>>> = std::sync::OnceLock::new();

impl Config {
    /// Update the live in-memory config snapshot so background threads (e.g. MCP) don't re-read/re-parse YAML from disk.
    pub fn set_cached(cfg: &Config) {
        #[cfg(not(test))]
        if let Ok(mut g) = LIVE_CONFIG.get_or_init(|| std::sync::RwLock::new(None)).write() {
            *g = Some(std::sync::Arc::new(cfg.clone()));
        }
        #[cfg(test)]
        let _ = cfg;
    }

    /// Fast read of the current in-memory config; falls back to `Config::load()` before the app has started (CLI/tests).
    pub fn cached() -> Result<std::sync::Arc<Config>> {
        #[cfg(not(test))]
        if let Some(c) = LIVE_CONFIG.get_or_init(|| std::sync::RwLock::new(None)).read().ok().and_then(|g| g.clone()) {
            return Ok(c);
        }
        Self::load().map(std::sync::Arc::new)
    }

    /// Load the user config and its merged YAML base in one pass (avoids reading and merging twice at startup).
    pub fn load_with_base() -> Result<(Config, Value)> {
        let path = config_path();
        if !path.exists() {
            std::fs::create_dir_all(config_dir())?;
            std::fs::write(&path, STARTER_YAML)?;
        }
        #[cfg(not(test))]
        kept_back_on();
        let text = std::fs::read_to_string(&path)?;
        let base = Self::merged(&text).with_context(|| format!("in {}", path.display()))?;
        let cfg: Config = serde_yaml::from_value(base.clone()).with_context(|| format!("in {}", path.display()))?;
        Self::set_cached(&cfg);
        Ok((cfg, base))
    }

    pub fn defaults() -> Config {
        serde_yaml::from_value(default_value().clone()).expect("default config is valid")
    }

    /// Load the user config, writing a small starter file on first run (defaults fill in the rest).
    pub fn load() -> Result<Config> {
        let path = config_path();
        if !path.exists() {
            std::fs::create_dir_all(config_dir())?;
            std::fs::write(&path, STARTER_YAML)?;
        }
        #[cfg(not(test))]
        kept_back_on();
        let text = std::fs::read_to_string(&path)?;
        let cfg = Self::parse(&text).with_context(|| format!("in {}", path.display()))?;
        Self::set_cached(&cfg);
        Ok(cfg)
    }

    pub fn parse(text: &str) -> Result<Config> {
        Ok(serde_yaml::from_value(Self::merged(text)?)?)
    }

    /// The defaults with the user's file on top, then this computer's own settings, as YAML (what spaces'
    /// `settings` go on top of).
    pub fn merged(text: &str) -> Result<Value> {
        #[allow(unused_mut)]
        let mut base = Self::merged_shared(text)?;
        #[cfg(not(test))]
        if let Some(here) = std::fs::read_to_string(this_mac_path()).ok().and_then(|t| serde_yaml::from_str::<Value>(&t).ok()).filter(|v| v.is_mapping()) {
            merge(&mut base, here);
        }
        // Spaces and profiles just brought from another browser, until they're kept.
        #[cfg(not(test))]
        crate::moving::onto(&crate::moving::overlays(), &mut base, crate::moving::own_spaces(text).is_some());
        // The look the chosen layout brings goes on top; it can't reach anything but the look (see window_layout.rs).
        #[cfg(not(test))]
        if let Some(over) = base.get("layout").and_then(|l| l.get("arrangement")).and_then(|a| a.as_str()).and_then(crate::window_layout::active).and_then(|l| l.overlay()) {
            merge(&mut base, over);
        }
        Ok(base)
    }

    /// The defaults with the user's (shared, synced) file on top, without this computer's own settings.
    pub fn merged_shared(text: &str) -> Result<Value> {
        let mut base: Value = default_value().clone();
        let user: Value = serde_yaml::from_str(text)?;
        // Defaults, then the old browser's shortcuts, then the user's own keybindings.
        if let Some(keys) = user.get("shortcuts_like").and_then(|v| v.as_str()).and_then(shortcuts_like_keys) {
            let mut over = serde_yaml::Mapping::new();
            over.insert("keybindings".into(), keys);
            // In these ⌘D bookmarks or pins, so Valerie doesn't take it from every app for the command bar.
            let free: Value = serde_yaml::from_str("\"CmdOrCtrl+D\": null")?;
            over.insert("global_keybindings".into(), free);
            merge(&mut base, Value::Mapping(over));
        }
        if !user.is_null() {
            merge(&mut base, user);
        }
        Ok(base)
    }

    /// These settings with a space's own `settings` on top (None when it has none).
    pub fn for_space(&self, base: &Value, space: &str) -> Option<Result<Config>> {
        let over = self.spaces.iter().find(|s| s.name == space)?.settings.clone()?;
        let mut v = base.clone();
        merge(&mut v, serde_yaml::to_value(over).ok()?);
        // A space with its own layout gets that layout's look too.
        #[cfg(not(test))]
        if let Some(name) = v.get("layout").and_then(|l| l.get("arrangement")).and_then(|a| a.as_str()).filter(|a| *a != self.layout.arrangement) {
            if let Some(look) = crate::window_layout::active(name).and_then(|l| l.overlay()) {
                merge(&mut v, look);
            }
        }
        Some(serde_yaml::from_value(v).map_err(|e| anyhow::anyhow!("space {space:?} settings: {e}")))
    }

    pub fn theme(&self, r: Option<&ThemeRef>) -> Theme {
        match r {
            Some(ThemeRef::Inline(t)) => t.clone(),
            Some(ThemeRef::Named(n)) => self
                .themes
                .get(n)
                .cloned()
                .or_else(|| preset(n))
                .unwrap_or_else(|| preset("midnight").unwrap()),
            None => preset("midnight").unwrap(),
        }
    }

    pub fn theme_names(&self) -> Vec<String> {
        let mut v: Vec<String> = PRESETS.iter().map(|p| p.0.to_string()).collect();
        v.extend(self.themes.keys().cloned());
        v
    }

    /// Vaults a profile can use: its own first, then shared vaults that include it.
    /// The profile whose cookies extensions read (extensions.logins_from); None: they have their own.
    pub fn extensions_profile(&self) -> Option<&str> {
        let wanted = self.extensions.logins_from.trim();
        if wanted.eq_ignore_ascii_case("none") {
            return None;
        }
        let named = self.profiles.iter().find(|p| p.name.eq_ignore_ascii_case(wanted));
        named.or(self.profiles.first()).map(|p| p.name.as_str())
    }

    pub fn vaults_for(&self, profile: &str) -> Vec<String> {
        let mut v = vec![profile.to_string()];
        v.extend(self.passwords.shared.iter().filter(|s| s.profiles.iter().any(|p| p == profile)).map(|s| s.name.clone()));
        v
    }

    pub fn device_name(&self) -> String {
        if !self.sync.device.is_empty() {
            return self.sync.device.clone();
        }
        static HOST: std::sync::OnceLock<String> = std::sync::OnceLock::new();
        HOST.get_or_init(|| {
            #[cfg(target_os = "macos")]
            if let Some(n) = crate::platform::command("scutil").args(["--get", "ComputerName"]).output().ok().and_then(|o| String::from_utf8(o.stdout).ok()).map(|s| s.trim().to_string()).filter(|s| !s.is_empty()) {
                return n;
            }
            crate::platform::command("hostname")
                .arg("-s")
                .output()
                .ok()
                .and_then(|o| String::from_utf8(o.stdout).ok())
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| "device".into())
        })
        .clone()
    }
}

const PRESETS: &[(&str, &str, &[&str], &str)] = &[
    ("midnight", "dark", &["#171a2b", "#2a1f3d"], "#9d8cff"),
    ("rose", "dark", &["#2b1520", "#4a1f33"], "#ff7ab6"),
    ("forest", "dark", &["#10211b", "#1d3a2c"], "#5fd39a"),
    ("ocean", "dark", &["#0e1c2e", "#123a52"], "#4cc2ff"),
    ("grape", "dark", &["#1d1430", "#3b1f5e"], "#c58bff"),
    ("ember", "dark", &["#24130c", "#4a2412"], "#ff9a4c"),
    ("sand", "light", &["#f3e9dc", "#e8d5bf"], "#c2703d"),
    ("paper", "light", &["#f6f6f4", "#e9e9e6"], "#3d6bff"),
    ("black", "dark", &["#000000", "#000000"], "#9a9aff"),
];

pub fn preset(name: &str) -> Option<Theme> {
    PRESETS.iter().find(|p| p.0 == name).map(|p| Theme {
        mode: p.1.into(),
        background: p.2.iter().map(|s| s.to_string()).collect(),
        accent: p.3.into(),
        foreground: None,
    })
}

#[cfg(test)]
mod tests {
    use super::Config;

    #[test]
    fn a_settings_file_that_cant_be_read_isnt_taken_for_an_empty_one() {
        let dir = std::env::temp_dir().join(format!("valerie-config-{}", crate::crypt::hex(&crate::crypt::random::<6>())));
        std::fs::create_dir_all(&dir).unwrap();
        let (file, real) = (dir.join("config.yaml"), dir.join("dotfiles.yaml"));
        assert_eq!(super::existing_text(&file).unwrap(), None);
        std::fs::write(&real, [0xff, 0xfe, 0x00]).unwrap();
        assert!(super::existing_text(&real).is_err());
        // A link to the real file stays a link.
        #[cfg(unix)]
        {
            std::os::unix::fs::symlink(&real, &file).unwrap();
            super::replace_file(&file, "a: 1\n").unwrap();
            assert!(std::fs::symlink_metadata(&file).unwrap().is_symlink());
            assert_eq!(std::fs::read_to_string(&real).unwrap(), "a: 1\n");
        }
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn kept_on_flips_only_kept_section_false() {
        let k = super::kept_on;
        assert_eq!(k("sidebar:\n  kept_section: false   # hide it\n"), "sidebar:\n  kept_section: true   # hide it\n");
        assert_eq!(k("sidebar: { tab_height: 56, kept_section:false }"), "sidebar: { tab_height: 56, kept_section:true }");
        assert_eq!(k("sidebar:\n  kept_section: true\n"), "sidebar:\n  kept_section: true\n");
        assert_eq!(k("kept_section: falsey\nmy_kept_section_x: 1"), "kept_section: falsey\nmy_kept_section_x: 1");
        let flipped = k("spaces:\n  - name: A\n    settings: { sidebar: { kept_section: false } }\nsidebar:\n  kept_section: false\n");
        assert!(Config::parse(&flipped).unwrap().sidebar.kept_section);
        assert!(!flipped.contains("false"));
    }

    /// Each browser's shortcuts parse into real commands, sit over Valerie's, and the user's own keybindings still win.
    #[test]
    fn shortcuts_like_other_browsers() {
        for b in super::SHORTCUTS_LIKE.iter().filter(|b| **b != "valerie") {
            let c = Config::parse(&format!("shortcuts_like: {b}\n")).unwrap_or_else(|e| panic!("{b}: {e}"));
            let cmd = |k: &str| c.keybindings.get(k).cloned().flatten().and_then(|b| b.command()).map(|c| format!("{c:?}"));
            assert!(cmd("CmdOrCtrl+T").is_some_and(|c| c.contains("NewTab")), "{b}: ⌘T");
            assert!(cmd("CmdOrCtrl+Alt+J").is_some_and(|c| c.contains("OpenChats")), "{b}: chats lost");
            for (k, v) in &c.keybindings {
                assert!(v.as_ref().map_or(true, |b| b.command().is_some()), "{b}: {k} names no command");
            }
        }
        let c = Config::parse("shortcuts_like: chrome\nkeybindings:\n  \"CmdOrCtrl+D\": open_command_bar\n").unwrap();
        let d = |c: &Config| format!("{:?}", c.keybindings["CmdOrCtrl+D"].as_ref().and_then(|b| b.command()));
        assert!(d(&c).contains("OpenCommandBar") && d(&Config::defaults()).contains("OpenCommandBar"));
        assert!(d(&Config::parse("shortcuts_like: edge
").unwrap()).contains("ToggleFavorite"));
        assert!(super::shortcuts_like_keys("valerie").is_none());
        assert!(d(&Config::parse("shortcuts_like: arc\n").unwrap()).contains("TogglePin"));
        // ⌘D is only taken from other apps where it still opens the command bar, or where you say so.
        let everywhere = |t: &str| Config::parse(t).unwrap().global_keybindings.get("CmdOrCtrl+D").cloned().flatten().is_some();
        assert!(everywhere("") && !everywhere("shortcuts_like: helium\n"));
        assert!(everywhere("shortcuts_like: arc\nglobal_keybindings:\n  \"CmdOrCtrl+D\": open_command_bar\n"));
    }

    /// Older settings files said true or false; they still load, as always and never.
    #[test]
    fn scroll_long_titles_takes_old_true_and_false() {
        assert_eq!(Config::defaults().sidebar.scroll_long_titles, "hover");
        assert_eq!(Config::parse("sidebar:\n  scroll_long_titles: true\n").unwrap().sidebar.scroll_long_titles, "always");
        assert_eq!(Config::parse("sidebar:\n  scroll_long_titles: false\n").unwrap().sidebar.scroll_long_titles, "never");
    }

    #[test]
    fn sets_settings_in_place() {
        let text = "# mine\nprofiles:\n  - name: Me\nagents:\n  default: claude   # who answers\n  available:\n    claude: { cli: claude }\n\nsync: { repo: x }\n";
        let t = super::set_in_text(text, &["agents", "default"], "opencode").unwrap();
        assert!(t.contains("  default: opencode\n") && t.contains("# mine") && t.contains("    claude: { cli: claude }"));
        let t = super::set_in_text(&t, &["agents", "available", "opencode"], "{ cli: opencode, model: \"opencode/x-free\" }").unwrap();
        assert!(t.contains("    claude: { cli: claude }\n    opencode: { cli: opencode, model: \"opencode/x-free\" }\n"), "{t}");
        let t = super::set_in_text(&t, &["welcome"], "false").unwrap();
        assert!(t.ends_with("sync: { repo: x }\n\nwelcome: false\n"), "{t}");
        assert!(super::set_in_text(&t, &["sync", "repo"], "y").is_none());
        let blocks = "spaces:\n  - name: A\n    icon: x\n  - name: B\nwelcome: true\nlist:\n- a\n- b\n# end\n";
        let t = super::set_in_text(blocks, &["spaces"], "[{\"name\":\"B\"}]").unwrap();
        let t = super::set_in_text(&t, &["list"], "[c]").unwrap();
        assert_eq!(t, "spaces: [{\"name\":\"B\"}]\nwelcome: true\nlist: [c]\n# end\n");
        let t = super::set_in_text("", &["agents", "default"], "pi").unwrap();
        assert_eq!(t, "agents:\n  default: pi\n");
        let parsed: serde_yaml::Value = serde_yaml::from_str(&super::set_in_text(text, &["agents", "available", "pi"], "{ cli: pi }").unwrap()).unwrap();
        assert_eq!(parsed["agents"]["available"]["pi"]["cli"], "pi");
    }

    use super::*;

    #[test]
    fn defaults_parse_and_bindings_resolve() {
        let c = Config::defaults();
        assert!(c.keybindings.len() > 10);
        for (k, b) in &c.keybindings {
            assert!(b.as_ref().unwrap().command().is_some(), "binding {k}");
        }
    }

    #[test]
    fn starter_parses_and_task_schedules() {
        let c = Config::parse(STARTER_YAML).unwrap();
        assert_eq!(c.spaces.len(), 3);
        let daily = |at: &str, days: &str| Some(When::Daily { at: at.into(), days: days.into() });
        assert_eq!(parse_when("every day at 8am"), daily("08:00", "every day"));
        assert_eq!(parse_when("weekdays at 9"), daily("09:00", "weekdays"));
        assert_eq!(parse_when("Mondays and Fridays at 5:30 pm"), daily("17:30", "mon, fri"));
        assert_eq!(parse_when("17:00"), daily("17:00", "every day"));
        assert_eq!(parse_when("every 5 minutes"), Some(When::Every(300)));
        assert_eq!(parse_when("every 30m"), Some(When::Every(1800)));
        assert_eq!(parse_when("every 2 hours"), Some(When::Every(7200)));
        assert_eq!(parse_when("hourly"), Some(When::Every(3600)));
        assert_eq!(parse_when("when Valerie starts"), Some(When::OnStart));
        assert_eq!(parse_when("only when I ask"), Some(When::Manual));
        assert_eq!(parse_when("every morning"), None);
        assert_eq!(parse_when(&daily("08:00", "weekdays").unwrap().describe()), daily("08:00", "weekdays"));
    }

    #[test]
    fn user_overrides_merge() {
        let c = Config::parse("layout: { bezel: 8 }\nkeybindings: { \"CmdOrCtrl+D\": null }\n").unwrap();
        assert_eq!(c.layout.bezel, 8.0);
        assert_eq!(c.layout.sidebar_width, 248.0);
        assert!(c.keybindings["CmdOrCtrl+D"].is_none());
        assert!(c.keybindings.contains_key("CmdOrCtrl+L"));
    }

    /// An agent that isn't on this computer is replaced by one that is (with that one's own model), once noted.
    #[test]
    fn missing_agent_falls_back() {
        let Some(missing) = crate::ai::KINDS.iter().rev().find(|k| !super::installed(k.id)) else { return };
        let Some(present) = crate::ai::KINDS.iter().find(|k| super::installed(k.id)) else { return };
        let c = Config::parse(&format!("agents: {{ default: {}, available: {{ {}: {{ cli: {}, model: big-model }} }} }}\n", missing.id, missing.id, missing.id)).unwrap();
        let (name, def) = c.agent_named(missing.id);
        assert_eq!(name, present.id);
        assert_eq!(def.cli, present.id);
        assert!(def.model.is_empty(), "the missing agent's model went along: {}", def.model);
        assert!(super::take_fallback_note().is_some_and(|n| n.contains(missing.title)));
        let off = Config::parse(&format!("agents: {{ default: {}, fallback: false }}\n", missing.id)).unwrap();
        assert_eq!(off.agent_named(missing.id).0, missing.id);
    }

    #[test]
    fn stand_in_note_shows_once() {
        let file = std::env::temp_dir().join(format!("valerie-note-test-{}", crate::crypt::hex(&crate::crypt::random::<4>())));
        assert!(super::note_is_new_in(&file, "a"));
        assert!(!super::note_is_new_in(&file, "a"));
        assert!(super::note_is_new_in(&file, "b"));
        let _ = std::fs::remove_file(&file);
    }

    /// Stable by default; edge reads the edge feed, unless the feed was pointed somewhere of its own (a fork).
    #[test]
    fn update_channels_pick_their_feed() {
        let stable = Config::parse("").unwrap();
        assert_eq!(stable.updates.channel, "stable");
        assert_eq!(stable.updates.feed_url(), crate::update::STABLE_FEED);
        let edge = Config::parse("updates: { channel: edge }\n").unwrap();
        assert_eq!(edge.updates.feed_url(), crate::update::EDGE_FEED);
        let fork = Config::parse("updates: { channel: edge, feed: \"https://example.com/latest.json\" }\n").unwrap();
        assert_eq!(fork.updates.feed_url(), "https://example.com/latest.json");
    }

    /// Toggle Test Builds writes this-mac.yaml: turning them off also undoes an explicit edge feed (the owner's Mac
    /// was put on edge that way before channels existed), so it really goes back to stable.
    #[test]
    fn test_builds_toggle_writes_this_mac() {
        let _g = super::TEST_DIRS.lock().unwrap_or_else(|e| e.into_inner());
        let dir = std::env::temp_dir().join(format!("valerie-channel-test-{}", crate::crypt::hex(&crate::crypt::random::<4>())));
        std::env::set_var("VALERIE_CONFIG_DIR", &dir);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(super::this_mac_path(), format!("# mine\nupdates:\n  channel: edge\n  feed: \"{}\"\n", crate::update::EDGE_FEED)).unwrap();
        let read = || Config::parse(&std::fs::read_to_string(super::this_mac_path()).unwrap()).unwrap();
        assert_eq!(read().updates.feed_url(), crate::update::EDGE_FEED);
        super::set_this_mac_setting(&["updates", "channel"], "stable").unwrap();
        super::set_this_mac_setting(&["updates", "feed"], &serde_json::json!(crate::update::STABLE_FEED).to_string()).unwrap();
        assert_eq!(read().updates.channel, "stable");
        assert_eq!(read().updates.feed_url(), crate::update::STABLE_FEED);
        assert!(std::fs::read_to_string(super::this_mac_path()).unwrap().starts_with("# mine"));
        super::set_this_mac_setting(&["updates", "channel"], "edge").unwrap();
        assert_eq!(read().updates.feed_url(), crate::update::EDGE_FEED);
        std::env::remove_var("VALERIE_CONFIG_DIR");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn reference_quotes_default_yaml() {
        let tab = super::reference(&["sidebar", "tab_height"]).unwrap();
        assert!(tab.trim_start().starts_with("tab_height:") && tab.contains('#'), "{tab}");
        let logs = super::reference(&["logs"]).unwrap();
        assert!(logs.starts_with("# Valerie's log") && logs.contains("level: events"), "{logs}");
        assert!(super::reference(&["sidebar", "nope"]).is_none());
    }

    /// Agents' set_setting: real settings only, checked values, and the file is left alone when it's refused.
    #[test]
    fn change_setting_checks_before_keeping() {
        let _g = super::TEST_DIRS.lock().unwrap_or_else(|e| e.into_inner());
        let dir = std::env::temp_dir().join(format!("valerie-set-test-{}", crate::crypt::hex(&crate::crypt::random::<4>())));
        std::env::set_var("VALERIE_CONFIG_DIR", &dir);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(super::config_path(), "# mine\nsidebar:\n  tab_height: 30\n").unwrap();
        super::change_setting(&["sidebar", "tab_height"], "40", false).unwrap();
        super::change_setting(&["sites", "example.com", "ad_blocking"], "false", false).unwrap();
        let typo = super::change_setting(&["sidebar", "tab_hieght"], "40", false).unwrap_err().to_string();
        let bad = super::change_setting(&["logs", "level"], "\"loud\"", false).unwrap_err().to_string();
        let text = std::fs::read_to_string(super::config_path()).unwrap();
        std::env::remove_var("VALERIE_CONFIG_DIR");
        let _ = std::fs::remove_dir_all(&dir);
        assert!(typo.contains("isn't a setting"), "{typo}");
        assert!(bad.contains("level"), "{bad}");
        assert!(text.starts_with("# mine") && text.contains("tab_height: 40") && !text.contains("loud"), "{text}");
        assert!(text.contains("example.com"), "{text}");
    }
}
