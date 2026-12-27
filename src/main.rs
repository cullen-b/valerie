// No console window behind the app on Windows; command-line uses borrow the terminal they ran in (see main).
#![cfg_attr(all(windows, not(test)), windows_subsystem = "windows")]

mod action_wait;
mod agents;
mod app;
mod app_icons;
mod chromium;
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
mod chromium_extensions;
#[cfg(target_os = "macos")]
mod chromium_view;
#[cfg(target_os = "macos")]
mod webkit_storage;
#[cfg(target_os = "macos")]
mod early_zone;
#[cfg(target_os = "macos")]
mod client_certs;
mod cloud;
mod cloud_icloud;
mod cloud_google;
mod bangs;
mod blocking;
mod filter_regex;
mod filters;
mod bulk;
mod command;
mod history;
mod other_chats;
mod config;
mod connect;
mod crypt;
mod extensions;
#[cfg(target_os = "macos")]
mod ext_more;
mod chrome_store;
mod import;
mod moving;
mod moving_arc;
mod moving_ardia;
mod moving_chrome;
mod moving_chromium;
mod moving_dia;
mod moving_edge;
mod moving_firefox;
mod moving_firefox_tabs;
mod moving_leveldb;
mod moving_safari;
mod moving_sessions;
mod moving_vivaldi;
mod moving_zen;
#[cfg(test)]
mod ios_compat;
mod llm_guide;
mod mcp;
mod native_host;
mod office;
mod game_host;
mod page_frames;
mod page_history;
mod passwords;
mod phone_asks;
mod picked;
mod streaming;
mod phone_passkeys;
mod phone_requests;
mod otp;
mod permission_tile;
mod platform;
#[cfg(target_os = "windows")]
mod popup_win;
#[cfg(target_os = "macos")]
mod quick_fullscreen;
mod plugins;
mod programs;
mod projects;
mod cli;
mod remote;
#[cfg(target_os = "macos")]
mod reopen;
mod skills;
mod routing;
mod saved_settings;
mod sent_tabs;
mod space_edits;
mod state;
mod sync;
mod trust;
mod video;
mod window_layout;
mod github;
mod google;
mod ai;
mod update;
mod usage;
mod whats_new;
mod market;
mod log;
mod triage;
mod terminal;

use config::Config;

pub const HELP: &str = "valerie: a fast, configurable, agent-native browser

USAGE:
  valerie [URL...]        open the browser (URLs open like external links; forwarded if already running)
  valerie open <url>      open a page in a hidden tab; prints its number and its controls
  valerie read [url|tab]  print a page as Markdown (--focus <words>: only the parts about them)
  valerie script [file]   run a script of `await tools.<name>({…})` steps (standard input without a file)
  valerie call <tool> [json]  call a browser tool, e.g. valerie call list_tabs '{}'  (valerie call --help lists them)
  valerie screenshot [--full] [--tab N] [file.png]  save a picture of a tab (the active one; --full for the whole
                          page), to file.png or a Valerie Capture <time>.png here
  valerie programs        which AI apps and scripts may use Valerie (also: stop [name], refuse <name>)
  valerie remote          let agents on another computer use this browser, over SSH (add <ssh host>, remove <name>)
  valerie connect [app…] [--list] [--undo]
                          add Valerie to the AI apps here (Claude Code, Codex, Cursor, Gemini CLI, …)
  valerie skills          the note that tells AI apps how to use Valerie (also: add, remove, print)
  valerie mcp-config      print the settings any other MCP app needs to use Valerie
  valerie mcp-stdio       stdio <-> HTTP bridge for MCP clients that only speak stdio
  valerie sync-setup      create a private GitHub repo for tab sync (needs the gh CLI)
  valerie allow-from-sync list plugins and AI programs another machine sent that wait to be allowed here;
                          `allow-from-sync <name or program>` allows one
  valerie import-passwords <csv> [vault]  import a Chrome/Arc/Safari/1Password CSV export into a vault
  valerie default-config  print every config option with its default
  valerie llm-guide       print the guide that lets an AI assistant customise Valerie
  valerie extensions      list browser extensions, what won't work in each, and Safari extensions in your apps
  valerie extensions add <app | link | id>  add an app's Safari extension, or one from the Chrome Web Store
  valerie check-config    validate config.yaml and every plugin (prints exact errors)
  valerie strings         print Valerie's words, ready to translate into strings/<language>.yaml
  valerie paths           show config and data locations
  valerie changes         list every change to your settings and looks
  valerie changes back <id>   put them back exactly as they were at that change
  valerie saved-settings  list saved settings (also: save <name>, switch <name>, delete <name>)
  valerie triage          something's wrong: your AI (Claude Code or Codex) helps find why, even if Valerie won't open

  valerie <command> --help says more about one.";

/// How long ago, in plain words, for `valerie changes`.
fn ago(at: u64) -> String {
    match state::now().saturating_sub(at) {
        s if s < 3600 => format!("{}m ago", s / 60),
        s if s < 86400 => format!("{}h ago", s / 3600),
        s => format!("{}d ago", s / 86400),
    }
}

fn check_config() -> anyhow::Result<()> {
    let (problems, plugins) = config_problems();
    if problems.is_empty() {
        println!("OK: config and {plugins} plugin(s) are valid");
        Ok(())
    } else {
        for p in &problems {
            eprintln!("error: {p}");
        }
        std::process::exit(1)
    }
}

/// Every mistake `valerie check-config` would report, and how many plugins loaded.
pub fn config_problems() -> (Vec<String>, usize) {
    let mut problems = window_layout::problems(|plugin, file| {
        let dir = plugins::plugins_dir().join(plugin);
        dir.join(format!("{file}.html")).is_file()
    });
    match Config::load() {
        Ok(c) => {
            for (key, binding) in &c.keybindings {
                if let Some(b) = binding {
                    // A key sequence is shortcuts separated by spaces.
                    if key.split_whitespace().any(|k| k.parse::<muda::accelerator::Accelerator>().is_err()) || key.trim().is_empty() {
                        problems.push(format!("keybindings: {key:?} is not a valid shortcut"));
                    }
                    if b.command().is_none() {
                        problems.push(format!("keybindings: {key:?} has an unknown command {b:?}"));
                    }
                }
            }
            for s in &c.remember_account.sites {
                if s.pattern.trim().is_empty() {
                    problems.push("remember_account: a site has no `match` (the site, e.g. youtube.com)".into());
                } else if s.query.trim().is_empty() {
                    problems.push(format!("remember_account: {:?} has no `query` (the part of the address naming the account, e.g. authuser)", s.pattern));
                }
                if s.path.contains('/') {
                    problems.push(format!("remember_account: {:?} has path {:?}; give one folder name without slashes, e.g. u", s.pattern, s.path));
                }
            }
            for s in &c.spaces {
                if let Some(p) = &s.profile {
                    if !c.profiles.iter().any(|x| &x.name == p) {
                        problems.push(format!("spaces: {:?} uses profile {p:?}, which isn't in `profiles`", s.name));
                    }
                }
            }
            if !["slide", "fade", "none"].contains(&c.sidebar.folder_animation.as_str()) {
                problems.push(format!("sidebar: folder_animation is {:?}; use slide, fade or none", c.sidebar.folder_animation));
            }
            if !["card", "plain"].contains(&c.sidebar.folder_style.as_str()) {
                problems.push(format!("sidebar: folder_style is {:?}; use card or plain", c.sidebar.folder_style));
            }
            if !["each", "one"].contains(&c.sidebar.split_row_buttons.as_str()) {
                problems.push(format!("sidebar: split_row_buttons is {:?}; use each or one", c.sidebar.split_row_buttons));
            }
            if !["folder", "icons"].contains(&c.sidebar.compact_pinned.as_str()) {
                problems.push(format!("sidebar: compact_pinned is {:?}; use folder or icons", c.sidebar.compact_pinned));
            }
            if !["both", "title", "domain"].contains(&c.sidebar.medium_tab_text.as_str()) {
                problems.push(format!("sidebar: medium_tab_text is {:?}; use both, title or domain", c.sidebar.medium_tab_text));
            }
            for w in c.projects.pull_requests.iter().filter(|w| !["to_review", "mine"].contains(&w.as_str())) {
                problems.push(format!("projects: pull_requests has {w:?}; use to_review and mine"));
            }
            if !["branch", "folder", "none"].contains(&c.sidebar.local_site_label.as_str()) {
                problems.push(format!("sidebar: local_site_label is {:?}; use branch, folder or none", c.sidebar.local_site_label));
            }
            if !["hover", "always", "never"].contains(&c.sidebar.scroll_long_titles.as_str()) {
                problems.push(format!("sidebar: scroll_long_titles is {:?}; use hover, always or never", c.sidebar.scroll_long_titles));
            }
            if !["fade", "hover", "always"].contains(&c.little_window.top_bar.as_str()) {
                problems.push(format!("little_window: top_bar is {:?}; use fade, hover or always", c.little_window.top_bar));
            }
            if !["over", "above"].contains(&c.little_window.bar_reveal.as_str()) {
                problems.push(format!("little_window: bar_reveal is {:?}; use over or above", c.little_window.bar_reveal));
            }
            if !(1.0..=200.0).contains(&c.little_window.reveal_zone) {
                problems.push(format!("little_window: reveal_zone is {}; use pixels from 1 to 200", c.little_window.reveal_zone));
            }
            if !(0.0..=40.0).contains(&c.little_window.page_corner_radius) {
                problems.push(format!("little_window: page_corner_radius is {}; use pixels from 0 to 40", c.little_window.page_corner_radius));
            }
            if !["room", "over"].contains(&c.little_window.full_screen_bar.as_str()) {
                problems.push(format!("little_window: full_screen_bar is {:?}; use room or over", c.little_window.full_screen_bar));
            }
            if !(16.0..=120.0).contains(&c.sidebar.tab_height) {
                problems.push(format!("sidebar: tab_height is {}; use a number of pixels from 16 to 120", c.sidebar.tab_height));
            }
            problems.extend(phone_requests::problems(&c.mobile));
            if !["first", "last"].contains(&c.mobile.space.position.as_str()) {
                problems.push(format!("mobile: space.position is {:?}; use first or last", c.mobile.space.position));
            }
            if !["mobile", "last_used"].contains(&c.mobile.open_in.as_str()) {
                problems.push(format!("mobile: open_in is {:?}; use mobile or last_used", c.mobile.open_in));
            }
            if !["auto", "beside", "bottom"].contains(&c.mobile.bar.position.as_str()) {
                problems.push(format!("mobile: bar.position is {:?}; use auto, beside or bottom", c.mobile.bar.position));
            }
            if !["always", "when_useful"].contains(&c.mobile.bar.back_button.as_str()) {
                problems.push(format!("mobile: bar.back_button is {:?}; use always or when_useful", c.mobile.bar.back_button));
            }
            if !["bottom", "side"].contains(&c.mobile.tab_list_from.as_str()) {
                problems.push(format!("mobile: tab_list_from is {:?}; use bottom or side", c.mobile.tab_list_from));
            }
            if !["sidebar", "sheet"].contains(&c.mobile.hidden_sidebar_opens.as_str()) {
                problems.push(format!("mobile: hidden_sidebar_opens is {:?}; use sidebar or sheet", c.mobile.hidden_sidebar_opens));
            }
            if c.mobile.space_icons > 20 {
                problems.push(format!("mobile: space_icons is {}; use a number from 0 to 20", c.mobile.space_icons));
            }
            if !["close", "sync"].contains(&c.mobile.pull_down_list.as_str()) {
                problems.push(format!("mobile: pull_down_list is {:?}; use close or sync", c.mobile.pull_down_list));
            }
            if !["blank_space", "controls", "anywhere"].contains(&c.mobile.space_swipe.as_str()) {
                problems.push(format!("mobile: space_swipe is {:?}; use blank_space, controls or anywhere", c.mobile.space_swipe));
            }
            if !["auto", "sideways", "up_down"].contains(&c.mobile.strip_space_swipe.as_str()) {
                problems.push(format!("mobile: strip_space_swipe is {:?}; use auto, sideways or up_down", c.mobile.strip_space_swipe));
            }
            if !["side", "as_upright"].contains(&c.mobile.unfolded_sideways.as_str()) {
                problems.push(format!("mobile: unfolded_sideways is {:?}; use side or as_upright", c.mobile.unfolded_sideways));
            }
            if !["short", "full"].contains(&c.mobile.first_tour.as_str()) {
                problems.push(format!("mobile: first_tour is {:?}; use short or full", c.mobile.first_tour));
            }
            if !["both", "sidebar", "space"].contains(&c.mobile.unfolded_blank_swipe.as_str()) {
                problems.push(format!("mobile: unfolded_blank_swipe is {:?}; use both, sidebar or space", c.mobile.unfolded_blank_swipe));
            }
            if !["page", "theme", "off"].contains(&c.mobile.clock_glass.as_str()) {
                problems.push(format!("mobile: clock_glass is {:?}; use page, theme or off", c.mobile.clock_glass));
            }
            if c.mobile.space.liquid_glass.as_bool().is_none() && c.mobile.space.liquid_glass.as_str() != Some("same") {
                problems.push("mobile: space.liquid_glass has to be same, true or false".into());
            }
            if !(0.0..=120.0).contains(&c.mobile.bar.bottom_gap) {
                problems.push(format!("mobile: bar.bottom_gap is {}; use points from 0 to 120", c.mobile.bar.bottom_gap));
            }
            if !(0.0..=60.0).contains(&c.mobile.sidebar_corner_radius) {
                problems.push(format!("mobile: sidebar_corner_radius is {}; use points from 0 to 60", c.mobile.sidebar_corner_radius));
            }
            if !["right", "left"].contains(&c.mobile.sidebar_side.as_str()) {
                problems.push(format!("mobile: sidebar_side is {:?}; use right or left", c.mobile.sidebar_side));
            }
            for (name, v) in [("double_tap_link", &c.mobile.double_tap_link), ("two_finger_tap_link", &c.mobile.two_finger_tap_link)] {
                if !["background_tab", "new_tab", "off"].contains(&v.as_str()) {
                    problems.push(format!("mobile: {name} is {v:?}; use background_tab, new_tab or off"));
                }
            }
            if !["command_bar", "zoom", "off"].contains(&c.mobile.double_tap_page.as_str()) {
                problems.push(format!("mobile: double_tap_page is {:?}; use command_bar, zoom or off", c.mobile.double_tap_page));
            }
            if !["command_bar", "off"].contains(&c.mobile.double_tap_controls.as_str()) {
                problems.push(format!("mobile: double_tap_controls is {:?}; use command_bar or off", c.mobile.double_tap_controls));
            }
            if !(0.0..=10.0).contains(&c.mobile.tab_menu_after) {
                problems.push(format!("mobile: tab_menu_after is {}; use seconds from 0 to 10", c.mobile.tab_menu_after));
            }
            if !["menu", "close", "off"].contains(&c.mobile.double_tap_saved_tab.as_str()) {
                problems.push(format!("mobile: double_tap_saved_tab is {:?}; use menu, close or off", c.mobile.double_tap_saved_tab));
            }
            if !["menu", "off"].contains(&c.mobile.double_tap_tab.as_str()) {
                problems.push(format!("mobile: double_tap_tab is {:?}; use menu or off", c.mobile.double_tap_tab));
            }
            if !["new_tab", "this_tab"].contains(&c.mobile.address_on_saved_tab.as_str()) {
                problems.push(format!("mobile: address_on_saved_tab is {:?}; use new_tab or this_tab", c.mobile.address_on_saved_tab));
            }
            if !(0.1..=2.0).contains(&c.mobile.double_tap_wait) {
                problems.push(format!("mobile: double_tap_wait is {}; use seconds from 0.1 to 2", c.mobile.double_tap_wait));
            }
            if !["full", "light", "off"].contains(&c.mobile.haptics.as_str()) {
                problems.push(format!("mobile: haptics is {:?}; use full, light or off", c.mobile.haptics));
            }
            if !["anywhere", "edge"].contains(&c.mobile.page_swipe.as_str()) {
                problems.push(format!("mobile: page_swipe is {:?}; use anywhere or edge", c.mobile.page_swipe));
            }
            let ai = &c.mobile.search.ask_ai;
            if ai != "off" && !c.site_search.iter().any(|(k, v)| v.is_some() && k.eq_ignore_ascii_case(ai)) {
                problems.push(format!("mobile: search.ask_ai is {ai:?}; use a name from site_search, or false"));
            }
            let own = &c.mobile.private_tabs.search_engine;
            if !own.is_empty() && !own.contains("%s") {
                problems.push(format!("mobile: private_tabs.search_engine is {own:?}; it needs %s where the words go"));
            }
            if !["bottom", "top"].contains(&c.mobile.search.field.as_str()) {
                problems.push(format!("mobile: search.field is {:?}; use bottom or top", c.mobile.search.field));
            }
            problems.extend(c.mobile.vpn.problems());
            if !["never", "shown", "hidden"].contains(&c.mobile.sidebar.as_str()) {
                problems.push(format!("mobile: sidebar is {:?}; use never, shown or hidden", c.mobile.sidebar));
            }
            if !["downloads", "valerie"].contains(&c.mobile.downloads.folder.as_str()) {
                problems.push(format!("mobile: downloads.folder is {:?}; use downloads or valerie", c.mobile.downloads.folder));
            }
            if !(1..=20).contains(&c.mobile.live_tabs) {
                problems.push(format!("mobile: live_tabs is {}; use a number from 1 to 20", c.mobile.live_tabs));
            }
            if !["site", "tab"].contains(&c.tabs.zoom.as_str()) {
                problems.push(format!("tabs: zoom is {:?}; use site or tab", c.tabs.zoom));
            }
            if !["auto", "light", "sepia", "gray", "dark", "black"].contains(&c.reader_view.theme.as_str()) {
                problems.push(format!("reader_view: theme is {:?}; use auto, light, sepia, gray, dark or black", c.reader_view.theme));
            }
            if !["errors", "events", "verbose"].contains(&c.logs.level.as_str()) {
                problems.push(format!("logs: level is {:?}; use errors, events or verbose", c.logs.level));
            }
            if !["summary", "open", "hidden"].contains(&c.chats.steps.as_str()) {
                problems.push(format!("chats: steps is {:?}; use summary, open or hidden", c.chats.steps));
            }
            if !["tab", "float", "chats"].contains(&c.chats.from_space.as_str()) {
                problems.push(format!("chats: from_space is {:?}; use tab, float or chats", c.chats.from_space));
            }
            for s in c.pages.sizes.iter().filter(|s| crate::app::page_size_of(s, &[]).is_none()) {
                problems.push(format!("pages: sizes has {s:?}; use a name and a size, like phone 390x844 or narrow 600"));
            }
            for (place, s) in c.chats.snooze.iter().map(|s| ("chats", s)).chain(c.tabs.snooze.iter().map(|s| ("tabs", s))) {
                let waits = place == "tabs" && crate::app::pull_requests::SNOOZES.iter().any(|(n, _)| n == s);
                if s != "custom" && !waits && !crate::app::snooze_choice_ok(s) {
                    problems.push(format!("{place}: snooze has {s:?}; use hour, three_hours, evening, tomorrow, next_week, custom or a length of time like 2h"));
                }
            }
            for a in c.chats.other_apps.apps.iter().filter(|a| !other_chats::SOURCES.iter().any(|s| s.0 == a.as_str())) {
                problems.push(format!("chats: other_apps.apps has {a:?}; use claude, codex, opencode or t3"));
            }
            for a in c.chats.show.iter().filter(|a| !other_chats::SOURCES.iter().any(|s| s.0 == a.as_str()) && ai::kind(a).is_none()) {
                problems.push(format!("chats: show has {a:?}; use claude, codex, opencode, t3, pi, cursor or hermes"));
            }
            if !["installed", "all"].contains(&c.chats.agent_menu.as_str()) {
                problems.push(format!("chats: agent_menu is {:?}; use installed or all", c.chats.agent_menu));
            }
            if !["auto", "always", "never"].contains(&c.chats.worktrees.as_str()) {
                problems.push(format!("chats: worktrees is {:?}; use auto, always or never", c.chats.worktrees));
            }
            if !["ask", "always", "never"].contains(&c.mcp.connect_ai_apps.as_str()) {
                problems.push(format!("mcp: connect_ai_apps is {:?}; use ask, always or never", c.mcp.connect_ai_apps));
            }
            let sets: Vec<&str> = mcp::TOOL_SETS.iter().map(|(s, _)| *s).chain(["all"]).collect();
            for bad in c.mcp.tool_sets.iter().filter(|s| !sets.contains(&s.as_str())) {
                problems.push(format!("mcp: tool_sets has {bad:?}; use any of {}", sets.join(", ")));
            }
            if !(1..=32).contains(&c.mcp.crawl_pages_at_once) {
                problems.push(format!("mcp: crawl_pages_at_once is {}; use 1 to 32", c.mcp.crawl_pages_at_once));
            }
            if !["block", "bar", "underline"].contains(&c.terminal_panel.cursor.as_str()) {
                problems.push(format!("terminal_panel: cursor is {:?}; use block, bar or underline", c.terminal_panel.cursor));
            }
            if !(4.0..=60.0).contains(&c.terminal_panel.font_size) {
                problems.push(format!("terminal_panel: font_size is {}; use 4 to 60 (pixels)", c.terminal_panel.font_size));
            }
            if !["top", "bottom"].contains(&c.tabs.new_tab_position.as_str()) {
                problems.push(format!("tabs: new_tab_position is {:?}; use top or bottom", c.tabs.new_tab_position));
            }
            if !["previous", "neighbor"].contains(&c.tabs.after_close.as_str()) {
                problems.push(format!("tabs: after_close is {:?}; use previous or neighbor", c.tabs.after_close));
            }
            if !["open", "all"].contains(&c.tabs.next_tab.as_str()) {
                problems.push(format!("tabs: next_tab is {:?}; use open or all", c.tabs.next_tab));
            }
            if !["webkit", "chromium"].contains(&c.pages.engine.as_str()) {
                problems.push(format!("pages: engine is {:?}; use webkit or chromium", c.pages.engine));
            }
            if !["here", "editor"].contains(&c.pages.markdown_edit.as_str()) {
                problems.push(format!("pages: markdown_edit is {:?}; use here or editor", c.pages.markdown_edit));
            }
            if !["auto", "light", "dark"].contains(&c.pages.markdown_theme.as_str()) {
                problems.push(format!("pages: markdown_theme is {:?}; use auto, light or dark", c.pages.markdown_theme));
            }
            if !["off", "system", "always"].contains(&c.pages.dark_mode.as_str()) {
                problems.push(format!("pages: dark_mode is {:?}; use off, system or always", c.pages.dark_mode));
            }
            if !["allow", "muted", "block"].contains(&c.pages.self_playing_videos.as_str()) {
                problems.push(format!("pages: self_playing_videos is {:?}; use allow, muted or block", c.pages.self_playing_videos));
            }
            if !["adapt", "off"].contains(&c.pages.strict_sites.as_str()) {
                problems.push(format!("pages: strict_sites is {:?}; use adapt or off", c.pages.strict_sites));
            }
            const GAMES: [&str; 10] = ["random", "blackjack", "poker", "baccarat", "roulette", "slots", "hearts", "spades", "bridge", "german_whist"];
            if !GAMES.contains(&c.pages.offline_game_pick.as_str()) {
                problems.push(format!("pages: offline_game_pick is {:?}; use one of {}", c.pages.offline_game_pick, GAMES.join(", ")));
            }
            if !["none", "invert"].contains(&c.pages.dark_fallback.as_str()) {
                problems.push(format!("pages: dark_fallback is {:?}; use none or invert", c.pages.dark_fallback));
            }
            for (name, v) in [("camera", &c.permissions.camera), ("microphone", &c.permissions.microphone), ("location", &c.permissions.location)] {
                if !["ask", "allow", "deny"].contains(&v.as_str()) {
                    problems.push(format!("permissions: {name} is {v:?}; use ask, allow or deny"));
                }
            }
            for (name, def) in c.agents.available.iter().filter_map(|(n, d)| d.as_ref().map(|d| (n, d))) {
                if def.command.is_empty() && ai::kind(if def.cli.is_empty() { name } else { &def.cli }).is_none() {
                    problems.push(format!("agents.available.{name}: cli {:?} isn't one Valerie knows (claude, codex, opencode, pi, cursor, hermes); use `command` for anything else", def.cli));
                }
            }
            let u = &c.agents.use_for;
            for (job, name) in [("default", &c.agents.default), ("chat", &u.chat), ("find", &u.find), ("tasks", &u.tasks), ("customize", &u.customize)] {
                if !name.is_empty() && !c.agents.available.get(name).is_some_and(Option::is_some) && ai::kind(name).is_none() {
                    problems.push(format!("agents: {job} uses {name:?}, which isn't under agents.available"));
                }
            }
            for t in c.all_tasks() {
                if t.schedule().is_none() {
                    problems.push(format!("tasks: {:?} has when {:?}; try \"every day at 8am\", \"weekdays at 9\", \"every 5 minutes\", \"when Valerie starts\" or \"only when I ask\"", t.name, t.when));
                }
                if !["", "page", "chat", "notify"].contains(&t.result.as_str()) {
                    problems.push(format!("tasks: {:?} has result {:?}; use page, chat or notify", t.name, t.result));
                }
                if !t.space.is_empty() && !c.spaces.iter().any(|s| s.name == t.space) {
                    problems.push(format!("tasks: {:?} lives in space {:?}, which isn't in `spaces`", t.name, t.space));
                }
                if t.want.trim().is_empty() {
                    problems.push(format!("tasks: {:?} needs `want` (what to do, in plain words)", t.name));
                }
                if !t.agent.is_empty() && !c.agents.available.get(&t.agent).is_some_and(Option::is_some) && ai::kind(&t.agent).is_none() {
                    problems.push(format!("tasks: {:?} uses agent {:?}, which isn't under agents.available", t.name, t.agent));
                }
            }
            for (name, a) in c.ai_actions.iter().filter_map(|(n, a)| a.as_ref().map(|a| (n, a))) {
                if !["page", "chat"].contains(&a.mode.as_str()) {
                    problems.push(format!("ai_actions.{name}: mode is {:?}; use page or chat", a.mode));
                }
                if !a.agent.is_empty() && !c.agents.available.get(&a.agent).is_some_and(Option::is_some) && ai::kind(&a.agent).is_none() {
                    problems.push(format!("ai_actions.{name}: agent {:?} isn't under agents.available", a.agent));
                }
            }
            if !["read", "ask", "full"].contains(&c.chats.access.as_str()) {
                problems.push(format!("chats: access is {:?}; use read, ask or full", c.chats.access));
            }
            if !["", "low", "medium", "high", "max"].contains(&c.chats.effort.as_str()) {
                problems.push(format!("chats: effort is {:?}; use low, medium, high, max or \"\"", c.chats.effort));
            }
            if !["", "space"].contains(&c.chats.theme.as_str()) && !c.theme_names().contains(&c.chats.theme) {
                problems.push(format!("chats: theme {:?} isn't a theme; use one of {} or \"space\"", c.chats.theme, c.theme_names().join(", ")));
            }
            if !["search", "best_match"].contains(&c.command_bar.top_result.as_str()) {
                problems.push(format!("command_bar: top_result is {:?}; use search or best_match", c.command_bar.top_result));
            }
            if !["ask", "allow", "deny"].contains(&c.notifications.websites.as_str()) {
                problems.push(format!("notifications: websites is {:?}; use ask, allow or deny", c.notifications.websites));
            }
            for (site, v) in &c.notifications.sites {
                if !["allow", "deny"].contains(&v.as_str()) {
                    problems.push(format!("notifications.sites: {site} is {v:?}; use allow or deny"));
                }
            }
            if !["window", "tab"].contains(&c.links.popups.as_str()) {
                problems.push(format!("links: popups is {:?}; use window or tab", c.links.popups));
            }
            if !config::SHORTCUTS_LIKE.contains(&c.shortcuts_like.as_str()) {
                problems.push(format!("shortcuts_like is {:?}; use one of {}", c.shortcuts_like, config::SHORTCUTS_LIKE.join(", ")));
            }
            if !["floating", "classic"].contains(&c.links.popup_look.as_str()) {
                problems.push(format!("links: popup_look is {:?}; use floating or classic", c.links.popup_look));
            }
            if !platform::TERMINALS.iter().any(|t| t.eq_ignore_ascii_case(&c.terminal)) {
                problems.push(format!("terminal is {:?}; use one of {}", c.terminal, platform::TERMINALS.join(", ")));
            }
            if c.editor.trim().is_empty() {
                problems.push("editor is empty; use default, textedit, an app's name or a terminal editor like vim".into());
            }
            if !c.plugin_marketplace.index.starts_with("https://") && !c.plugin_marketplace.index.starts_with("file://") {
                problems.push(format!("plugin_marketplace: index is {:?}; it has to be an https:// address", c.plugin_marketplace.index));
            }
            if c.plugin_marketplace.repo.split('/').filter(|s| !s.is_empty()).count() != 2 {
                problems.push(format!("plugin_marketplace: repo is {:?}; write it as owner/name", c.plugin_marketplace.repo));
            }
            if !["auto", "ask", "off"].contains(&c.updates.install.as_str()) {
                problems.push(format!("updates: install is {:?}; use auto, ask or off", c.updates.install));
            }
            if !c.updates.feed.starts_with("https://") && !c.updates.feed.starts_with("file://") {
                problems.push(format!("updates: feed is {:?}; it has to be an https:// address", c.updates.feed));
            }
            if !["modern", "classic"].contains(&c.passwords.mac_keychain.as_str()) {
                problems.push(format!("passwords: mac_keychain is {:?}; use modern or classic", c.passwords.mac_keychain));
            }
            if !["valerie", "keychain"].contains(&c.passwords.webcrypto_key.as_str()) {
                problems.push(format!("passwords: webcrypto_key is {:?}; use valerie or keychain", c.passwords.webcrypto_key));
            }
            if !["failed", "always", "never"].contains(&c.passwords.passkey_safari_button.as_str()) {
                problems.push(format!("passwords: passkey_safari_button is {:?}; use failed, always or never", c.passwords.passkey_safari_button));
            }
            if !["auto", "on", "off"].contains(&c.passwords.offer_passkeys.as_str()) {
                problems.push(format!("passwords: offer_passkeys is {:?}; use auto, on or off", c.passwords.offer_passkeys));
            }
            if !["reject", "hide", "off"].contains(&c.privacy.cookie_banners.as_str()) {
                problems.push(format!("privacy: cookie_banners is {:?}; use reject, hide or off", c.privacy.cookie_banners));
            }
            if !["serif", "sans", "mono"].contains(&c.reader_view.font.as_str()) {
                problems.push(format!("reader_view: font is {:?}; use serif, sans or mono", c.reader_view.font));
            }
            if !(1.0..=3.0).contains(&c.reader_view.line_height) {
                problems.push(format!("reader_view: line_height is {}; use a number from 1 to 3, like 1.65", c.reader_view.line_height));
            }
            if !["pin", "star", "favicons"].contains(&c.sidebar.pinned_folder_icon.as_str()) {
                problems.push(format!("sidebar: pinned_folder_icon is {:?}; use pin, star or favicons", c.sidebar.pinned_folder_icon));
            }
            for (name, site) in c.site_search.iter().filter_map(|(n, s)| s.as_ref().map(|s| (n, s))) {
                if !site.url.contains("%s") || !site.url.starts_with("http") {
                    problems.push(format!("site_search: {name:?} url must start with http and contain %s where the search goes"));
                }
                if site.keywords.iter().any(|k| k.trim().is_empty() || k.contains(' ')) {
                    problems.push(format!("site_search: {name:?} keywords must be single words"));
                }
            }
            for (name, url) in c.bangs.iter().filter_map(|(n, u)| u.as_ref().map(|u| (n, u))) {
                if !url.starts_with("http") || name.contains(char::is_whitespace) {
                    problems.push(format!("bangs: {name:?} must be one word, with an address that starts with http (%s in it is where the search goes)"));
                }
            }
            for (site, profile) in c.site_profiles.iter().filter_map(|(k, v)| v.as_ref().map(|v| (k, v))) {
                if !c.profiles.iter().any(|x| &x.name == profile) {
                    problems.push(format!("site_profiles: {site:?} uses profile {profile:?}, which isn't in `profiles`"));
                }
            }
            for r in &c.routes {
                if !c.spaces.iter().any(|s| s.name == r.space) {
                    problems.push(format!("routes: {:?} sends links to space {:?}, which isn't in `spaces`", r.pattern, r.space));
                }
            }
            problems.extend(check_new_settings(&c));
        }
        Err(e) => problems.push(format!("config.yaml: {e:#}")),
    }
    problems.extend(config::unknown_keys(&std::fs::read_to_string(config::config_path()).unwrap_or_default()));
    if let Ok(here) = std::fs::read_to_string(config::this_mac_path()) {
        match serde_yaml::from_str::<serde_yaml::Value>(&here) {
            Ok(_) => problems.extend(config::unknown_keys(&here).into_iter().map(|u| format!("this-mac.yaml: {u}"))),
            Err(e) => problems.push(format!("this-mac.yaml: {e}")),
        }
    }
    let (plugins, errors) = plugins::load_all();
    problems.extend(errors.into_iter().map(|e| format!("plugin {e}")));
    (problems, plugins.len())
}

/// Checks for the settings that change Valerie's menus, sites, rules, window and the rest.
fn check_new_settings(c: &Config) -> Vec<String> {
    let mut p = Vec::new();
    let one_of = |p: &mut Vec<String>, what: String, v: &str, allowed: &[&str]| {
        if !allowed.contains(&v) {
            p.push(format!("{what} is {v:?}; use {}", allowed.join(", ")));
        }
    };
    one_of(&mut p, "updates: channel".into(), &c.updates.channel, &["stable", "edge"]);
    one_of(&mut p, "agents: fallback_note".into(), &c.agents.fallback_note, &["once", "every_launch"]);
    one_of(&mut p, "mcp: network_log".into(), &c.mcp.network_log, &["when_asked", "always", "never"]);
    one_of(&mut p, "mcp: new_programs".into(), &c.mcp.new_programs, &["ask", "allow", "read_only", "refuse"]);
    let own = c.mcp.agent_space.trim();
    if !own.is_empty() && own != programs::CLEAN && !c.spaces.iter().any(|s| s.name == own) {
        p.push(format!("mcp: agent_space is {own:?}, but there's no space called that (use a space's name, clean, or \"\")"));
    }
    for h in &c.streaming.hide {
        one_of(&mut p, "streaming: hide".into(), h, &["email", "phone", "card", "key", "ip"]);
    }
    one_of(&mut p, "capture: element_in_menu".into(), &c.capture.element_in_menu, &["local", "always", "never"]);
    one_of(&mut p, "mcp: ask_on_phone".into(), &c.mcp.ask_on_phone, &["away", "always", "never"]);
    one_of(&mut p, "links: switch_to_open_tab".into(), &c.links.switch_to_open_tab, &["localhost", "any_site", "off"]);
    one_of(&mut p, "vim: hint_labels".into(), &c.vim.hint_labels, &["stable", "reading_order"]);
    one_of(&mut p, "vim: hint_mode".into(), &c.vim.hint_mode, &["stay", "once"]);
    one_of(&mut p, "app: linux_nvidia_fix".into(), &c.app.linux_nvidia_fix, &["auto", "on", "off"]);
    const PARTS: &[&str] = &["url", "favorites", "widgets", "space_name", "pinned", "chats", "kept", "today", "now_playing", "spaces"];
    for part in &c.sidebar.order {
        one_of(&mut p, "sidebar: order has".into(), part, PARTS);
    }
    const MENUS: &[&str] = &["Valerie", "Edit", "Tabs", "Spaces", "View", "Tools", "Plugins", "Window"];
    for m in &c.menu.hide {
        if !MENUS.iter().any(|x| x.eq_ignore_ascii_case(m)) {
            p.push(format!("menu: hide has {m:?}; menus are {}", MENUS.join(", ")));
        }
    }
    if c.menu.hide.iter().any(|m| m.eq_ignore_ascii_case("Valerie")) {
        p.push("menu: the Valerie menu can't be hidden (it holds Quit)".into());
    }
    if !c.menu.quit_shortcut.trim().is_empty() && c.menu.quit_shortcut.parse::<muda::accelerator::Accelerator>().is_err() {
        p.push(format!("menu: quit_shortcut {:?} isn't a shortcut (e.g. \"CmdOrCtrl+Q\", or \"\" for none)", c.menu.quit_shortcut));
    }
    for name in c.menu.commands.keys() {
        if command::Command::from_name(name).is_none() && !command::WITH_ARGS.iter().any(|(n, _)| n == name) {
            p.push(format!("menu: commands has {name:?}, which isn't a command (see `valerie llm-guide`)"));
        }
    }
    for (what, b) in [("back_button", &c.mouse.back_button), ("forward_button", &c.mouse.forward_button), ("sidebar_back_button", &c.mouse.sidebar_back_button), ("sidebar_forward_button", &c.mouse.sidebar_forward_button), ("middle_click_tab", &c.mouse.middle_click_tab)] {
        if b.as_ref().is_some_and(|b| b.command().is_none()) {
            p.push(format!("mouse: {what} isn't a command"));
        }
    }
    for (what, list) in [("dock_menu", &c.app.dock_menu), ("menu_bar_menu", &c.app.menu_bar_menu)] {
        if let Some(b) = list.iter().find(|b| b.command().is_none()) {
            p.push(format!("app: {what} has {b:?}, which isn't a command"));
        }
    }
    let icon = c.app.icon.trim();
    if !icon.is_empty() && app_icons::named(icon).is_none() {
        let path = icon.strip_prefix("~/").map(|r| dirs::home_dir().unwrap_or_default().join(r)).unwrap_or_else(|| icon.into());
        if !path.exists() {
            p.push(format!("app: icon {icon:?} isn't one of Valerie's icons or a picture that's there"));
        }
    }
    for (key, b) in c.global_keybindings.iter().filter_map(|(k, b)| b.as_ref().map(|b| (k, b))) {
        if platform::hotkey_code(key).is_none() {
            p.push(format!("global_keybindings: {key:?} can't be a global shortcut (use modifiers and a letter, digit, F-key, arrow or Space)"));
        }
        if b.command().is_none() {
            p.push(format!("global_keybindings: {key:?} has an unknown command {b:?}"));
        }
    }
    for l in c.content_blocking.lists.iter().filter(|l| !l.starts_with("https://") && !l.starts_with("http://")) {
        p.push(format!("content_blocking.lists: {l:?} isn't an http(s) address"));
    }
    for (i, r) in c.rules.iter().enumerate() {
        let kinds = [&r.block, &r.redirect, &r.hide, &r.header].iter().filter(|k| !k.trim().is_empty()).count();
        if kinds != 1 {
            p.push(format!("rules: rule {} needs exactly one of block, redirect, hide or header", i + 1));
        }
        if !r.redirect.trim().is_empty() && !r.to.starts_with("http") {
            p.push(format!("rules: rule {} redirects but `to` isn't an http(s) address", i + 1));
        }
        if !r.to.is_empty() && r.redirect.trim().is_empty() {
            p.push(format!("rules: rule {} has `to` without `redirect`", i + 1));
        }
        if !r.header.trim().is_empty() && routing::headers(std::slice::from_ref(r), "https://x/").is_empty() && r.site.is_empty() {
            p.push(format!("rules: rule {} header should look like \"Name: value\"", i + 1));
        }
        if !r.block.trim().is_empty() && !blocking::usable_rule(r) {
            p.push(format!("rules: rule {} block {:?} can't be used (it matches everything, or uses an option Valerie can't do)", i + 1, r.block));
        }
    }
    const LINK_KEYS: &[&str] = &["middle_click", "cmd_click", "shift_click", "option_click", "cmd_shift_click", "option_shift_click"];
    const LINK_ACTIONS: &[&str] = &["background_tab", "new_tab", "split", "peek", "little_window", "default"];
    for (site, s) in c.sites.iter().filter_map(|(k, v)| v.as_ref().map(|v| (k, v))) {
        for (k, v) in [("camera", &s.camera), ("microphone", &s.microphone), ("location", &s.location), ("notifications", &s.notifications)] {
            if let Some(v) = v {
                one_of(&mut p, format!("sites.{site}: {k}"), v, &["ask", "allow", "deny"]);
            }
        }
        if let Some(v) = &s.dark_mode {
            one_of(&mut p, format!("sites.{site}: dark_mode"), v, &["off", "always"]);
        }
        if let Some(v) = &s.popups {
            one_of(&mut p, format!("sites.{site}: popups"), v, &["window", "tab"]);
        }
        if let Some(v) = &s.cookie_banners {
            one_of(&mut p, format!("sites.{site}: cookie_banners"), v, &["reject", "hide", "off"]);
        }
        if let Some(v) = &s.engine {
            one_of(&mut p, format!("sites.{site}: engine"), v, &["webkit", "chromium"]);
        }
        if let Some(v) = &s.self_playing_videos {
            one_of(&mut p, format!("sites.{site}: self_playing_videos"), v, &["allow", "muted", "block"]);
        }
        if let Some(v) = &s.strict_sites {
            one_of(&mut p, format!("sites.{site}: strict_sites"), v, &["adapt", "off"]);
        }
        if s.zoom.is_some_and(|z| !(25.0..=500.0).contains(&z)) {
            p.push(format!("sites.{site}: zoom is a percent from 25 to 500"));
        }
        for (name, l) in s.hints.iter().flatten() {
            let l = l.to_lowercase();
            if l.is_empty() || l.len() > 4 || !l.chars().all(|ch| ch.is_ascii_alphanumeric()) {
                p.push(format!("sites.{site}: hints.{name:?} must be 1 to 4 letters or digits"));
            } else if let Some((other, _)) = s.hints.iter().flatten().find(|(o, ol)| *o != name && l.starts_with(&ol.to_lowercase())) {
                p.push(format!("sites.{site}: hints.{name:?} ({l}) starts with {other:?}'s letters, so it could never be typed"));
            }
        }
        for (k, v) in s.links.iter().flatten() {
            one_of(&mut p, format!("sites.{site}: links key"), k, LINK_KEYS);
            one_of(&mut p, format!("sites.{site}: links.{k}"), v, LINK_ACTIONS);
        }
    }
    let lang = c.language.trim();
    if !lang.is_empty() && lang != "en" && !config::config_dir().join("strings").join(format!("{lang}.yaml")).exists() {
        p.push(format!("language is {lang:?} but there's no strings/{lang}.yaml in the config folder (`valerie strings` prints what to translate)"));
    } else if !lang.is_empty() && lang != "en" {
        let path = config::config_dir().join("strings").join(format!("{lang}.yaml"));
        if let Err(e) = serde_yaml::from_str::<std::collections::HashMap<String, String>>(&std::fs::read_to_string(&path).unwrap_or_default()) {
            p.push(format!("strings/{lang}.yaml: {e} (it should be \"English\": \"yours\" pairs)"));
        }
    }
    one_of(&mut p, "sync: through".into(), &c.sync.through, &["github", "icloud", "google"]);
    if c.sync.through == "icloud" && !cfg!(target_os = "macos") {
        p.push("sync: through is icloud, which only works on a Mac".into());
    }
    one_of(&mut p, "window: vibrancy".into(), &c.window.vibrancy, &["none", "sidebar", "window"]);
    one_of(&mut p, "window: traffic_lights".into(), &c.window.traffic_lights, &["auto", "show", "hide"]);
    if !(0.3..=1.0).contains(&c.window.opacity) {
        p.push(format!("window: opacity is {}; use a number from 0.3 to 1", c.window.opacity));
    }
    for r in &c.downloads.rules {
        if r.pattern.trim().is_empty() && r.site.trim().is_empty() {
            p.push("downloads: a rule needs `match` (like \"*.pdf\") or `site`".into());
        }
    }
    if let Some(name) = c.start_page.strip_prefix("plugin:") {
        if !plugins::plugins_dir().join(name.trim()).join("start.html").exists() {
            p.push(format!("start_page: plugin {:?} has no start.html", name.trim()));
        }
    } else {
        one_of(&mut p, "start_page".into(), &c.start_page, &["logo", "wordmark", "blank"]);
    }
    if let Some(name) = extensions::for_new_tabs(&c.new_tab_url) {
        if !extensions::find(&extensions::dir(&c.extensions)).iter().any(|e| e.new_tab && (name.is_empty() || e.name == name)) {
            let which = if name.is_empty() { "no extension here".to_string() } else { format!("no extension called {name:?}") };
            p.push(format!("new_tab_url: {which} has a page for new tabs, so the command bar opens instead"));
        }
    }
    if let Some(f) = config::start_background_file(&c.start_background).filter(|f| !f.is_file()) {
        p.push(format!("start_background: there's no picture at {}", f.display()));
    }
    for k in c.agents.instructions_for.keys() {
        one_of(&mut p, "agents: instructions_for has".into(), k, &["chat", "find", "tasks", "customize"]);
    }
    let base = config::Config::merged(&std::fs::read_to_string(config::config_path()).unwrap_or_default()).unwrap_or_default();
    for s in &c.spaces {
        if let Some(over) = &s.settings {
            if let Some(Err(e)) = c.for_space(&base, &s.name) {
                p.push(format!("{e:#}"));
            }
            for u in config::unknown_keys(&serde_yaml::to_string(over).unwrap_or_default()) {
                p.push(format!("spaces: {:?} settings: {u}", s.name));
            }
        }
    }
    let ext = extensions::dir(&c.extensions);
    for e in std::fs::read_dir(&ext).into_iter().flatten().flatten().filter(|e| e.path().is_dir()) {
        if !extensions::find(&ext).iter().any(|f| f.dir == e.path()) {
            p.push(format!("extensions: {} has no readable manifest.json", e.file_name().to_string_lossy()));
        }
    }
    for name in c.extensions.turned_off.iter().filter(|n| !ext.join(n).join("manifest.json").exists()) {
        p.push(format!("extensions.turned_off: there's no extension called {name} in {}", ext.display()));
    }
    p
}

/// One copy per data folder: two would each save their own tabs over the other's. Holds the folder's lock while this copy
/// runs, or gives the process that has it. `replacing`: the copy before this one may still be quitting.
fn only_copy(replacing: bool) -> Result<Option<std::fs::File>, u32> {
    use std::io::{Read, Seek, Write};
    let path = config::data_dir().join("running.lock");
    let _ = std::fs::create_dir_all(config::data_dir());
    let Ok(mut f) = std::fs::File::options().create(true).read(true).write(true).truncate(false).open(&path) else { return Ok(None) };
    let start = std::time::Instant::now();
    loop {
        match f.try_lock() {
            Ok(()) => {
                let _ = f.set_len(0).and_then(|_| f.rewind()).and_then(|_| write!(f, "{}", std::process::id()));
                return Ok(Some(f));
            }
            Err(std::fs::TryLockError::WouldBlock) if start.elapsed().as_secs() < 10 && replacing => std::thread::sleep(std::time::Duration::from_millis(100)),
            // The old copy hangs while it quits: it saved long ago, and you're waiting for this one.
            Err(std::fs::TryLockError::WouldBlock) if replacing => return Ok(None),
            Err(std::fs::TryLockError::WouldBlock) => {
                let mut pid = String::new();
                let _ = f.read_to_string(&mut pid);
                return Err(pid.trim().parse().unwrap_or(0));
            }
            // A drive that knows no locks.
            Err(_) => return Ok(None),
        }
    }
}

/// `valerie screenshot [--full] [--tab N] [--width W] [file.png]`: a tab's picture, written where you say.
fn screenshot(port: u16, args: &[String]) -> anyhow::Result<()> {
    let (mut a, mut file) = (serde_json::json!({}), None);
    let mut it = args.iter();
    while let Some(arg) = it.next() {
        match arg.as_str() {
            "--full" | "-f" => a["full_page"] = true.into(),
            "--tab" | "--width" => {
                let n: i64 = it.next().and_then(|v| v.parse().ok()).ok_or_else(|| anyhow::anyhow!("{arg} needs a number"))?;
                a[arg.trim_start_matches('-')] = n.into();
            }
            s if s.starts_with('-') => anyhow::bail!("usage: valerie screenshot [--full] [--tab N] [--width W] [file.png]"),
            s => file = Some(std::path::PathBuf::from(s)),
        }
    }
    let req = serde_json::json!({ "jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": { "name": "screenshot", "arguments": a } });
    let (status, body) = mcp::post_local(port, &mcp::load_or_create_token(), &req.to_string()).map_err(|_| anyhow::anyhow!("Valerie isn't running"))?;
    let v: serde_json::Value = serde_json::from_str(&body).map_err(|_| anyhow::anyhow!("HTTP {status}: {body}"))?;
    let content = v["result"]["content"].as_array().cloned().unwrap_or_default();
    let Some(png) = content.iter().find(|c| c["type"] == "image").and_then(|c| mcp::unbase64(c["data"].as_str()?)) else {
        let why = content.iter().filter_map(|c| c["text"].as_str()).collect::<Vec<_>>().join(" ");
        anyhow::bail!("no picture: {}", if why.is_empty() { v["error"]["message"].as_str().unwrap_or("unknown error") } else { &why });
    };
    let file = file.unwrap_or_else(|| std::path::PathBuf::from(format!("Valerie Capture {}.png", platform::local_timestamp())));
    std::fs::write(&file, png)?;
    println!("{}", file.display());
    Ok(())
}

fn call(port: u16, tool: &str, args: &str) -> anyhow::Result<()> {
    let arguments: serde_json::Value = serde_json::from_str(if args.trim().is_empty() { "{}" } else { args })?;
    let req = serde_json::json!({ "jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": { "name": tool, "arguments": arguments, "_meta": { "valerie/json": true } } });
    let (status, body) = mcp::post_local(port, &mcp::load_or_create_token(), &req.to_string())
        .map_err(|_| anyhow::anyhow!("Valerie isn't running"))?;
    let v: serde_json::Value = serde_json::from_str(&body).map_err(|_| anyhow::anyhow!("HTTP {status}: {body}"))?;
    let r = &v["result"];
    // `valerie call … | head`: once the reader has gone, stop quietly instead of panicking on the closed pipe.
    let say = |line: String| {
        use std::io::Write;
        if let Err(e) = writeln!(std::io::stdout(), "{line}") {
            std::process::exit(if e.kind() == std::io::ErrorKind::BrokenPipe { 0 } else { 1 });
        }
    };
    for c in r["content"].as_array().into_iter().flatten() {
        match c["type"].as_str() {
            Some("text") => say(c["text"].as_str().unwrap_or("").to_string()),
            Some("image") => {
                // Save images (screenshots) to a file so scripts and assistants can open them.
                let path = std::env::temp_dir().join(format!("valerie-{tool}-{}.png", state::now()));
                match mcp::unbase64(c["data"].as_str().unwrap_or("")).map(|png| std::fs::write(&path, png)) {
                    Some(Ok(())) => say(format!("[image saved to {}]", path.display())),
                    _ => say(format!("[{} image that could not be saved]", c["mimeType"].as_str().unwrap_or(""))),
                }
            }
            _ => {}
        }
    }
    if r["isError"].as_bool() == Some(true) || v.get("error").is_some() {
        if let Some(e) = v.get("error") {
            eprintln!("valerie call {tool}: {}", e["message"].as_str().map_or_else(|| e.to_string(), str::to_string));
        }
        std::process::exit(1);
    }
    Ok(())
}

/// WebKitGTK's DMA-BUF renderer draws blank or white pages with NVIDIA's own driver (tauri-apps/tauri#9394), so it's
/// turned off there (app.linux_nvidia_fix) before the first webview reads the variable. One the user set is kept.
#[cfg(target_os = "linux")]
fn linux_nvidia_fix(setting: &str) {
    const VAR: &str = "WEBKIT_DISABLE_DMABUF_RENDERER";
    // Set by an earlier Valerie (a restart inherits its environment), not the user: decide again.
    const OURS: &str = "VALERIE_SET_DMABUF_OFF";
    if std::env::var_os(OURS).is_some() {
        std::env::remove_var(VAR);
        std::env::remove_var(OURS);
    }
    if let Some(v) = std::env::var_os(VAR) {
        log::line("graphics", format!("{VAR}={} was set before Valerie started; kept", v.to_string_lossy()));
        return;
    }
    let nvidia = std::path::Path::new("/sys/module/nvidia").exists() || std::path::Path::new("/proc/driver/nvidia/version").exists();
    let off = match setting {
        "on" => true,
        "off" => false,
        _ => nvidia,
    };
    if off {
        std::env::set_var(VAR, "1");
        std::env::set_var(OURS, "1");
    }
    let driver = if nvidia { "loaded" } else { "not loaded" };
    let renderer = if off { "turned off" } else { "left on" };
    log::line("graphics", format!("linux_nvidia_fix: {setting}; NVIDIA driver {driver}: WebKit's DMA-BUF renderer {renderer}"));
}

fn main() -> anyhow::Result<()> {
    #[cfg(target_os = "macos")]
    if std::env::args_os().nth(1).is_some_and(|a| a == terminal::HELPER) {
        return terminal::helper(&std::env::args_os().skip(2).collect::<Vec<_>>());
    }
    #[cfg(target_os = "macos")]
    if chromium::installed().is_some() {
        early_zone::register();
    }
    #[cfg(windows)]
    let _ = unsafe { windows::Win32::System::Console::AttachConsole(windows::Win32::System::Console::ATTACH_PARENT_PROCESS) };
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.first().is_some_and(|a| a == phone_passkeys::HELPER) {
        return phone_passkeys::helper();
    }
    if let Some(text) = cli::help(&args) {
        println!("{text}");
        return Ok(());
    }
    app::trace("main");
    let loaded = Config::load_with_base();
    app::trace("config read");
    log::init(loaded.as_ref().map_or(Config::defaults().logs.keep_days, |(c, _)| c.logs.keep_days));
    log::set_level(&loaded.as_ref().map_or(Config::defaults().logs.level, |(c, _)| c.logs.level.clone()));
    // A panic inside a WebKit callback aborts the app with no message; this puts what and where in the log first.
    let default_hook = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        let what = info.payload().downcast_ref::<&str>().copied().or_else(|| info.payload().downcast_ref::<String>().map(String::as_str)).unwrap_or("panic");
        log::line("panic", format!("{what} at {}", info.location().map_or_else(String::new, |l| l.to_string())));
        default_hook(info);
    }));
    let (config, base_config) = loaded.unwrap_or_else(|e| {
        log::line("config", format!("config error, using defaults: {e:#}"));
        let mut defaults = Config::defaults();
        // Logins are stored by profile name: a test instance with a broken config must not fall back to the real ones.
        if update::is_test_instance() {
            defaults.profiles.iter_mut().for_each(|p| p.name = format!("Test {}", p.name));
            defaults.spaces.iter_mut().for_each(|s| s.profile = s.profile.take().map(|p| format!("Test {p}")));
        }
        Config::set_cached(&defaults);
        (defaults, serde_yaml::Value::Null)
    });
    #[cfg(target_os = "macos")]
    passwords::keychain::configure(config.passwords.mac_keychain != "classic", config.passwords.icloud_keychain);
    if let Some(done) = cli::run(&args, &config) {
        return done;
    }
    match args.first().map(String::as_str) {
        Some("-h" | "--help" | "help") => {
            println!("{HELP}");
            return Ok(());
        }
        Some("--version") | Some("version") => {
            println!("Valerie {}", app::version());
            return Ok(());
        }
        Some("mcp-stdio") => {
            let flag = |name: &str| args.iter().position(|a| a == name).and_then(|i| args.get(i + 1)).cloned();
            return mcp::stdio_bridge(&config.mcp, flag("--access"), flag("--chat"), flag("--tools"), flag("--key"));
        }
        Some("sync-setup") => return sync::setup(),
        Some("allow-from-sync") => {
            let t = trust::load();
            match args.get(1..).map(|a| a.join(" ")).filter(|a| !a.is_empty()) {
                Some(what) if trust::allow_plugin(&what) => println!("Allowed the plugin {what} on this computer."),
                Some(what) if trust::allow_program(&what) => println!("Allowed the AI program `{what}` on this computer."),
                Some(what) => anyhow::bail!("nothing called {what:?} is waiting (run `valerie allow-from-sync` to see what is)"),
                None if t.held_plugins.is_empty() && t.held_programs.is_empty() => println!("Nothing from other machines is waiting."),
                None => {
                    for name in t.held_plugins.keys() {
                        println!("plugin {name}:");
                        for p in trust::powers(&trust::files_in(&plugins::plugins_dir().join(name))) {
                            println!("  {p}");
                        }
                    }
                    for p in &t.held_programs {
                        println!("AI program: {p}");
                    }
                    println!("\nAllow one with `valerie allow-from-sync <plugin name or the program exactly as shown>`.");
                }
            }
            return Ok(());
        }
        Some("connect") => return connect::cli(&args[1..], config.mcp.install_skill),
        Some("mcp-config") => {
            let token = mcp::load_or_create_token();
            let exe = connect::exe()?;
            let port = config.mcp.port;
            println!("Most apps (stdio; no token needed):\n{}\n", serde_json::to_string_pretty(&serde_json::json!({ "mcpServers": { "valerie": { "command": exe, "args": ["mcp-stdio"] } } }))?);
            println!("Apps that take a URL (Streamable HTTP):\n  url: http://127.0.0.1:{port}/mcp\n  header: Authorization: Bearer {token}\n");
            println!("Claude Code:\n  claude mcp add --scope user valerie -- \"{exe}\" mcp-stdio\n");
            println!("Or let Valerie add itself to every AI app it finds: valerie connect");
            return Ok(());
        }
        Some("import-passwords") => {
            let Some(file) = args.get(1) else { anyhow::bail!("usage: valerie import-passwords <export.csv> [vault]") };
            let vault = args.get(2).cloned().or_else(|| config.profiles.first().map(|p| p.name.clone())).unwrap_or_else(|| "Personal".into());
            let n = passwords::import_csv(std::path::Path::new(file), &vault)?;
            println!("Imported {n} passwords into the {vault} vault. Delete the CSV now: it holds your passwords in plain text.");
            return Ok(());
        }
        Some("llm-guide") => {
            print!("{}", llm_guide::guide());
            return Ok(());
        }
        Some("check-config") => return check_config(),
        Some("strings") => {
            print!("{}", llm_guide::strings_template());
            return Ok(());
        }
        Some("screenshot") => return screenshot(config.mcp.port, &args[1..]),
        Some("call") => {
            let Some(tool) = args.get(1) else { anyhow::bail!("usage: valerie call <tool> [json]") };
            return call(config.mcp.port, tool, args.get(2).map(String::as_str).unwrap_or("{}"));
        }
        // Which AI apps answer right now (installed, signed in, plan active).
        // The plugin marketplace from the command line (for people and their AI assistants); it has extensions too.
        Some("plugins") => {
            use anyhow::Context;
            let index = || market::fetch(&config.plugin_marketplace.index);
            let ext_dir = extensions::dir(&config.extensions);
            let tag = |e: &market::Entry| if e.is_extension() { "  [extension]" } else if e.is_layout() { "  [layout]" } else { "" };
            match args.get(1).map(String::as_str) {
                Some("search") => {
                    let q = args[2..].join(" ");
                    let all = index()?;
                    let hits = market::search(&all, &q);
                    if hits.is_empty() {
                        println!("No plugin or extension like that in the marketplace yet.");
                    }
                    for e in hits.iter().take(10) {
                        println!("{:<24} {}{}{}", e.name, e.description, tag(e), if e.programs.is_empty() { "" } else { "  [runs programs]" });
                    }
                }
                Some("install") => {
                    let name = args.get(2).context("usage: valerie plugins install <name> [--extension]")?;
                    let kind = args.iter().any(|a| a == "--extension").then_some(market::EXTENSION);
                    let all = index()?;
                    let e = market::find(&all, name, kind).with_context(|| format!("nothing called {name} in the marketplace"))?;
                    if !e.programs.is_empty() {
                        println!("{name} runs these on your computer:\n{}", e.programs.join("\n---\n"));
                    }
                    if !e.replaces.is_empty() {
                        println!("{name} replaces these windows of Valerie's (it asks before it does): {}", e.replaces.join(", "));
                    }
                    let dir = market::install(e, &plugins::plugins_dir(), &ext_dir)?;
                    let next = if e.is_extension() && !extensions::supported() { extensions::unsupported_reason() } else if e.is_extension() { "Valerie asks once before loading it" } else { "Valerie picks it up by itself" };
                    println!("Installed the {} {name} in {} ({next}).", e.noun(), dir.display());
                }
                Some(word @ ("on" | "off")) => {
                    let name = args.get(2).with_context(|| format!("usage: valerie plugins {word} <name> [--extension]"))?;
                    let kind = args.iter().any(|a| a == "--extension").then_some(market::EXTENSION);
                    let (dir, found) = market::local(name, kind, &plugins::plugins_dir(), &ext_dir)
                        .with_context(|| format!("no plugin or extension called {name} in {} or {}", plugins::plugins_dir().display(), ext_dir.display()))?;
                    let on = word == "on";
                    if found == market::EXTENSION {
                        extensions::set_on(&config.extensions, name, on)?;
                    } else {
                        plugins::set_enabled(&dir, on)?;
                    }
                    println!("Turned {word} the {found} {name}; a running Valerie follows by itself.");
                }
                Some("share") => {
                    let name = args.get(2).context("usage: valerie plugins share <name> [--extension]")?;
                    let kind = args.iter().any(|a| a == "--extension").then_some(market::EXTENSION);
                    // A layout of the user's own becomes a plugin with its panels, so it stands on its own.
                    let _ = window_layout::package(name, &config::config_dir().join("layouts"), &plugins::plugins_dir());
                    let (dir, _) = market::local(name, kind, &plugins::plugins_dir(), &ext_dir)
                        .with_context(|| format!("no plugin or extension called {name} in {} or {}", plugins::plugins_dir().display(), ext_dir.display()))?;
                    let token = github::token().context("sign in to GitHub first: run Set Up Sync in Valerie, or `gh auth login`")?;
                    let all = index().unwrap_or_default();
                    println!("Shared: {}", market::share(&dir, &config.plugin_marketplace.repo, &all, &token)?);
                }
                _ => {
                    let all = index()?;
                    let mine: Vec<String> = plugins::load_all().0.into_iter().map(|p| p.name).collect();
                    let exts: Vec<String> = extensions::find(&ext_dir).into_iter().map(|f| f.name).collect();
                    for e in &all {
                        let have = if e.is_extension() { exts.contains(&e.name) } else { mine.contains(&e.name) };
                        println!("{:<24} {}{}{}", e.name, e.description, tag(e), if have { "  (installed)" } else { "" });
                    }
                    println!("\nvalerie plugins search <words> | install <name> | on <name> | off <name> | share <name>  (add --extension when a plugin has the same name)");
                }
            }
            return Ok(());
        }
        Some("extensions") => {
            match args.get(1).map(String::as_str) {
                Some("add") => {
                    let what = args[2..].join(" ");
                    anyhow::ensure!(!what.trim().is_empty(), "usage: valerie extensions add <app name | Chrome Web Store link or extension id>");
                    let dir = extensions::dir(&config.extensions);
                    let next = if extensions::supported() { "Valerie asks once before loading it" } else { extensions::unsupported_reason() };
                    if let Some(app) = extensions::in_apps().into_iter().find(|a| a.app.eq_ignore_ascii_case(what.trim())) {
                        let name = extensions::add_from_app(&app, &dir)?;
                        println!("Added {}'s Safari extension as {} ({next}).", app.app, dir.join(&name).display());
                    } else if chrome_store::extension_id(&what).is_some() {
                        if !config.extensions.chrome_web_store {
                            anyhow::bail!("adding from the Chrome Web Store is off (extensions.chrome_web_store: false)");
                        }
                        let name = chrome_store::add(&what, &dir)?;
                        println!("Added {name} to {} ({next}).", dir.join(&name).display());
                        println!("This is the Chrome version, running on Safari's engine: many work, some don't. If the extension also comes as a Safari extension (often inside its Mac app), that one is the safer choice.");
                        if let Some(e) = extensions::find(&dir).into_iter().find(|e| e.name == name).filter(|e| !e.limits.is_empty()) {
                            let there = if config.extensions.in_chromium { " Sites that you open in Chromium have most of that." } else { "" };
                            println!("Won't work on Safari's engine: {}.{there}", e.limits.join(", "));
                        }
                    } else {
                        anyhow::bail!("{what} isn't an installed app with a Safari extension, a Chrome Web Store link, or an extension ID (run `valerie extensions` to see what's here)");
                    }
                }
                _ => {
                    let dir = extensions::dir(&config.extensions);
                    let found = extensions::find(&dir);
                    for e in &found {
                        let limits = if e.limits.is_empty() { String::new() } else { format!("  [won't work on Safari's engine: {}]", e.limits.join(", ")) };
                        println!("{:<24} {} {}{}{limits}", e.name, e.title, e.version, if e.appex { "  (Safari extension from an app)" } else { "" });
                    }
                    if found.is_empty() {
                        println!("No extensions in {} yet.", dir.display());
                    }
                    if !extensions::supported() {
                        println!("({})", extensions::unsupported_reason());
                    }
                    if config.extensions.offer_from_apps {
                        let have: Vec<std::path::PathBuf> = found.iter().filter(|e| e.appex).filter_map(|e| std::fs::canonicalize(&e.dir).ok()).collect();
                        let offers: Vec<_> = extensions::in_apps().into_iter().filter(|a| !have.contains(&std::fs::canonicalize(&a.appex).unwrap_or_default())).collect();
                        if !offers.is_empty() {
                            println!("\nSafari extensions in your apps (valerie extensions add <app>):");
                            for a in offers {
                                println!("  {}", a.app);
                            }
                        }
                    }
                    println!("\nvalerie extensions add <app name | Chrome Web Store link or extension id>");
                }
            }
            return Ok(());
        }
        Some("check-agents") => {
            let path = ai::search_path();
            for k in ai::KINDS {
                let status = if ai::find_bin(k, &path).is_none() {
                    "not installed".to_string()
                } else {
                    let (_, def) = config.agent_named(k.id);
                    match ai::probe(&def) {
                        Ok(()) => format!("works{}", if def.model.is_empty() { String::new() } else { format!(" ({})", def.model) }),
                        Err(e) => format!("doesn't answer: {e:#}"),
                    }
                };
                println!("{:<12} {status}", k.title);
            }
            return Ok(());
        }
        Some("effective-config") => {
            print!("# Every setting as it applies right now: Valerie's defaults with your config.yaml on top.\n{}", serde_yaml::to_string(&config)?);
            return Ok(());
        }
        Some("default-config") => {
            print!("{}", config::DEFAULT_YAML);
            return Ok(());
        }
        Some("triage") => return triage::run_cli(),
        Some("changes") => {
            match (args.get(1).map(String::as_str), args.get(2)) {
                (None, _) => {
                    for e in history::entries().iter().rev() {
                        println!("{}  {}  {} ({} changed)", e.id, ago(e.at), e.why, e.changed.len());
                    }
                }
                (Some("back"), Some(id)) => match history::go_back(id) {
                    Ok(e) => println!("{}", e.why),
                    Err(e) => anyhow::bail!(e),
                },
                _ => anyhow::bail!("use: valerie changes  |  valerie changes back <id>"),
            }
            return Ok(());
        }
        Some("saved-settings") => {
            let name = args.get(2..).map(|a| a.join(" ")).unwrap_or_default();
            let done = match args.get(1).map(String::as_str) {
                None | Some("list") => {
                    let current = saved_settings::current();
                    for n in saved_settings::list() {
                        println!("{}{n}", if current.as_deref() == Some(n.as_str()) { "* " } else { "  " });
                    }
                    println!("(in {})", saved_settings::dir().display());
                    return Ok(());
                }
                Some("save") => saved_settings::save(&name).map(|n| format!("Saved the settings in use as {n:?}")),
                Some("switch") => saved_settings::switch(&name, config.saved_settings.keep_changes).map(|n| format!("Switched to the settings {n:?}")),
                Some("delete") => saved_settings::delete(&name).map(|n| format!("Deleted the saved settings {n:?}")),
                _ => anyhow::bail!("use: valerie saved-settings [list | save <name> | switch <name> | delete <name>]"),
            }?;
            println!("{done}");
            return Ok(());
        }
        Some("paths") => {
            println!("config: {}\ndata:   {}\nlogs:   {}", config::config_path().display(), config::data_dir().display(), log::dir().display());
            return Ok(());
        }
        _ => {}
    }
    let urls: Vec<String> = args.into_iter().filter(|a| !a.starts_with('-')).collect();
    // Opened with nothing to open while it's already running: show the window instead of starting a second Valerie.
    let hand_over = if urls.is_empty() { vec!["valerie://show".to_string()] } else { urls.clone() };
    let replacing = std::env::var_os(mcp::RESTARTING).is_some();
    std::env::remove_var(mcp::RESTARTING);
    if config.mcp.enabled && !replacing && std::env::var_os(mcp::STARTED_FOR_AGENT).is_none() && mcp::forward_open(config.mcp.port, &hand_over) {
        return Ok(());
    }
    let _only = match only_copy(replacing) {
        Ok(f) => f,
        Err(pid) => {
            log::line("app", format!("Valerie is already running with this data folder (process {pid}): this copy stops, so neither overwrites the other's tabs"));
            eprintln!("Valerie is already running with the data in {} (process {pid}).", config::data_dir().display());
            platform::bring_forward(pid);
            return Ok(());
        }
    };
    log::line("app", format!("Valerie {} started on {}", app::version(), platform::os_version()));
    let crash = log::note_start(update::current(), &app::version());
    if update::roll_back_if_crashing(crash.as_ref(), config.updates.roll_back_on_crash) {
        return Ok(());
    }
    #[cfg(target_os = "macos")]
    reopen::after_a_crash(config.window.reopen_after_crash);
    std::thread::spawn(|| {
        std::thread::sleep(std::time::Duration::from_secs(log::HEALTHY_SECS));
        log::note_healthy();
        update::forget_previous();
    });
    // The app outlives the terminal it may have started from: closing that terminal mustn't close the browser.
    #[cfg(windows)]
    let _ = unsafe { windows::Win32::System::Console::FreeConsole() };
    // Webviews inside a window only work on X11; Wayland desktops run X11 apps through XWayland.
    #[cfg(target_os = "linux")]
    if std::env::var_os("GDK_BACKEND").is_none() {
        std::env::set_var("GDK_BACKEND", "x11");
    }
    #[cfg(target_os = "linux")]
    linux_nvidia_fix(&config.app.linux_nvidia_fix);
    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| app::run(config, base_config, urls))).unwrap_or_else(|panic| {
        #[cfg(target_os = "macos")]
        reopen::now();
        std::panic::resume_unwind(panic)
    });
    if let Err(e) = &result {
        log::line("app", format!("couldn't start: {e:#}"));
        #[cfg(windows)]
        platform::startup_error(&format!("Valerie couldn't start: {e:#}"));
    }
    result
}
